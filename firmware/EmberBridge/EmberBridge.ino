// ===========================================================================
//  Ember Bridge — ESP32 firmware
//
//  Sits in the car, listens for the Ember iPhone app over Bluetooth LE, and
//  pulses relay outputs wired to an aftermarket remote-start module
//  (e.g. a Fortin EVO-ONE on a 2019–2022 Mazda3 push-to-start).
//
//  Security, two layers:
//    1. BLE pairing with a 6-digit passkey (encrypted, bonded link).
//    2. Every command carries an HMAC-SHA256 over a one-time challenge,
//       keyed with a 32-byte secret only the bridge and your phone know.
//       A pairing alone cannot send commands, and recorded commands
//       cannot be replayed.
//  Family access: the owner can add up to 4 extra keys (one per family
//  member's phone) and remove any of them later. They are kept in flash
//  and can't manage keys or clear check-engine codes.
//
//  Requires:  Arduino-ESP32 core (2.x or 3.x) + library "NimBLE-Arduino" 2.x
//  Board:     any ESP32 dev board (ESP32-WROOM-32 tested target)
// ===========================================================================

#include <NimBLEDevice.h>
#include "mbedtls/md.h"
#include "esp_random.h"
#include "driver/twai.h"
#include <math.h>
#include <Preferences.h>
#include "config.h"

// ---- Protocol (must match CarProtocol.swift) ------------------------------
static const char* SERVICE_UUID   = "e1ff55ff-6a97-433b-bea8-9ec4b34f384e";
static const char* CHALLENGE_UUID = "19761279-973c-47a5-8d3d-08d03f22677c";
static const char* COMMAND_UUID   = "6a4d6a66-0fe9-48ca-878e-238060417a9d";
static const char* STATUS_UUID    = "7bdb2e96-9fcf-4522-b098-7264afa1c44d";
static const char* VEHICLE_UUID   = "c8877ecc-75f8-4914-a91b-f18cdebf0910";
static const char* DIAG_UUID      = "5d1f9f4a-3b8e-4c47-9a0e-2a6c1e7d8b31";

enum Command : uint8_t {
  CMD_LOCK   = 0x01,
  CMD_UNLOCK = 0x02,
  CMD_START  = 0x03,
  CMD_STOP   = 0x04,
  CMD_AUX1   = 0x05,
  CMD_HAZARDS_ON  = 0x06,
  CMD_HAZARDS_OFF = 0x07,
  CMD_PANIC_ON    = 0x08,
  CMD_PANIC_OFF   = 0x09,
  CMD_ALARM_ACK   = 0x0A,   // clear the "alarm went off" warning
  CMD_WALKAWAY_ON  = 0x0B,  // lock automatically after the phone walks away
  CMD_WALKAWAY_OFF = 0x0C,
  CMD_TRUNK        = 0x0D,  // pop the trunk / liftgate
  CMD_DTC_SCAN     = 0x0E,  // read check-engine codes (car must be on)
  CMD_DTC_CLEAR    = 0x0F,  // clear them (owner only)
  CMD_KEY_ADD      = 0x10,  // owner only: [0x10][slot][key XOR stream 32][mac16]
  CMD_KEY_REMOVE   = 0x11,  // owner only: [0x11][slot][32 zero bytes][mac16]
};

enum Result : uint8_t {
  RES_NONE            = 0,
  RES_OK              = 1,
  RES_BAD_AUTH        = 2,
  RES_ALREADY_RUNNING = 3,
  RES_NOT_RUNNING     = 4,
  RES_LOCKED_OUT      = 5,
  RES_BAD_FORMAT      = 6,
  RES_UNSUPPORTED     = 7,
  RES_CAR_OFF         = 8,   // needs the car on (ignition or engine)
  RES_OWNER_ONLY      = 9,   // a family key tried an owner-only action
};

// Status flags (byte 1 of the status packet)
static const uint8_t FLAG_RUNNING      = 0x01;
static const uint8_t FLAG_RUN_WIRED    = 0x02;
static const uint8_t FLAG_LOCK_KNOWN   = 0x04;
static const uint8_t FLAG_LOCKED       = 0x08;
static const uint8_t FLAG_HAZARDS      = 0x10;
static const uint8_t FLAG_PANIC        = 0x20;
static const uint8_t FLAG_ALARM        = 0x40;   // alarm went off, not yet acknowledged
static const uint8_t FLAG_ALARM_WIRED  = 0x80;
static const size_t  STATUS_LEN        = 10;

static const size_t NONCE_LEN = 16;
static const size_t MAC_LEN   = 16;   // truncated HMAC-SHA256
static const uint8_t DOMAIN[4] = {'E', 'M', 'B', 'R'};
static const size_t  KEY_OP_LEN = 1 + 1 + 32 + MAC_LEN;   // key management packet
static const uint8_t GUEST_SLOTS = 4;
static const uint8_t OWNER = 0xFF;                       // "slot" of the owner key

// ---- State ----------------------------------------------------------------
// preResult != RES_NONE => reject without acting. fromLte/nonce: came over cellular; report result back.
// slot: OWNER or the family key slot that signed it. key: new family key (CMD_KEY_ADD).
// (Plain struct so it also builds with older C++ settings; newQueued() fills in the defaults.)
struct QueuedCommand { uint8_t cmd; uint8_t preResult; uint8_t fromLte; uint8_t nonce[8];
                       uint8_t slot; uint8_t keySlot; uint8_t key[32]; };

static QueuedCommand newQueued() {
  QueuedCommand q;
  memset(&q, 0, sizeof(q));
  q.preResult = RES_NONE;
  q.slot = OWNER;
  return q;
}

static uint8_t  secretKey[32];
static uint8_t  guestKeys[GUEST_SLOTS][32];
static uint8_t  guestUsed = 0;            // bit n = slot n holds a key
static Preferences prefs;
static uint8_t  nonce[NONCE_LEN];
static QueueHandle_t cmdQueue;

static NimBLECharacteristic* challengeChar = nullptr;
static NimBLECharacteristic* statusChar    = nullptr;
static NimBLECharacteristic* vehicleChar   = nullptr;
static NimBLECharacteristic* diagChar      = nullptr;

static volatile uint8_t  badAuthCount = 0;
static volatile uint32_t lockoutUntilMs = 0;

static bool     engineRunning   = false;
static uint32_t runStartedMs    = 0;
static bool     runStartKnown   = false;  // false if engine was already running when we booted/noticed it
static bool     lockKnown       = false;
// Walk-away lock. The app re-sends the setting every time it connects, so it
// doesn't need to survive a power cut.
static bool              walkAwayOn       = false;
static volatile bool     awayPending      = false;
static volatile uint32_t disconnectedAtMs = 0;
static bool     locked          = false;
static uint8_t  lastResult      = RES_NONE;
static uint8_t  commandSeq      = 0;
static uint8_t  lastStatusSent[STATUS_LEN] = {0};
static bool     hazardsOn       = false;
static uint32_t hazardsOffAtMs  = 0;
static bool     panicOn         = false;
static uint32_t panicEndMs      = 0;
static bool     alarmTriggered  = false;

// ---- Helpers --------------------------------------------------------------
static int hexNibble(char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  return -1;
}

static bool parseSecret(const char* hex, uint8_t* out) {
  if (strlen(hex) != 64) return false;
  for (int i = 0; i < 32; i++) {
    int hi = hexNibble(hex[2 * i]), lo = hexNibble(hex[2 * i + 1]);
    if (hi < 0 || lo < 0) return false;
    out[i] = (uint8_t)((hi << 4) | lo);
  }
  return true;
}

static void newChallenge() {
  esp_fill_random(nonce, NONCE_LEN);
  if (challengeChar) challengeChar->setValue(nonce, NONCE_LEN);
}

static bool hmacFull(const uint8_t* key, const uint8_t* msg, size_t n, uint8_t* out32) {
  const mbedtls_md_info_t* info = mbedtls_md_info_from_type(MBEDTLS_MD_SHA256);
  return mbedtls_md_hmac(info, key, 32, msg, n, out32) == 0;
}

// MAC = first 16 bytes of HMAC-SHA256(key, "EMBR" || nonce || cmd). key = owner or a family key.
static bool computeMac(uint8_t cmd, const uint8_t* forNonce, uint8_t* macOut, const uint8_t* key = secretKey) {
  uint8_t msg[sizeof(DOMAIN) + NONCE_LEN + 1];
  memcpy(msg, DOMAIN, sizeof(DOMAIN));
  memcpy(msg + sizeof(DOMAIN), forNonce, NONCE_LEN);
  msg[sizeof(DOMAIN) + NONCE_LEN] = cmd;
  uint8_t full[32];
  if (!hmacFull(key, msg, sizeof(msg), full)) return false;
  memcpy(macOut, full, MAC_LEN);
  return true;
}

// ---- Family keys ----------------------------------------------------------
// Key management packet (owner key only), bound to the current challenge:
//   [op][slot][32 bytes][mac16]
//   bytes = new key XOR HMAC(owner, "EMBX" || nonce)       (so it never crosses the air in the clear)
//   mac   = HMAC(owner, "EMBK" || nonce || op || slot || bytes)[0..16]
static bool keyOpMac(const uint8_t* forNonce, const uint8_t* pkt, uint8_t* macOut) {
  uint8_t msg[4 + NONCE_LEN + 34];
  memcpy(msg, "EMBK", 4);
  memcpy(msg + 4, forNonce, NONCE_LEN);
  memcpy(msg + 4 + NONCE_LEN, pkt, 34);
  uint8_t full[32];
  if (!hmacFull(secretKey, msg, sizeof(msg), full)) return false;
  memcpy(macOut, full, MAC_LEN);
  return true;
}

static void keyStream(const uint8_t* forNonce, uint8_t* out32) {
  uint8_t msg[4 + NONCE_LEN];
  memcpy(msg, "EMBX", 4);
  memcpy(msg + 4, forNonce, NONCE_LEN);
  hmacFull(secretKey, msg, sizeof(msg), out32);
}

static void slotName(uint8_t slot, char* out) { snprintf(out, 8, "guest%u", slot); }

static void loadGuestKeys() {
  prefs.begin("ember", false);
  guestUsed = 0;
  for (uint8_t s = 0; s < GUEST_SLOTS; s++) {
    char name[8]; slotName(s, name);
    if (prefs.getBytes(name, guestKeys[s], 32) == 32) guestUsed |= (1 << s);
  }
}

static void storeGuestKey(uint8_t slot, const uint8_t* key) {
  char name[8]; slotName(slot, name);
  if (key) {
    memcpy(guestKeys[slot], key, 32);
    prefs.putBytes(name, key, 32);
    guestUsed |= (1 << slot);
  } else {
    memset(guestKeys[slot], 0, 32);
    prefs.remove(name);
    guestUsed &= ~(1 << slot);
  }
}

static bool constantTimeEqual(const uint8_t* a, const uint8_t* b, size_t n) {
  uint8_t diff = 0;
  for (size_t i = 0; i < n; i++) diff |= a[i] ^ b[i];
  return diff == 0;
}

static void setOutputIdle(int pin) {
  if (pin < 0) return;
  digitalWrite(pin, OUTPUT_ACTIVE_LEVEL == LOW ? HIGH : LOW);  // set level BEFORE enabling output: no boot glitch
  pinMode(pin, OUTPUT);
}

static void pulse(int pin) {
  if (pin < 0) return;
  digitalWrite(pin, OUTPUT_ACTIVE_LEVEL);
  delay(PULSE_MS);
  digitalWrite(pin, OUTPUT_ACTIVE_LEVEL == LOW ? HIGH : LOW);
}

static bool runStatusWired() { return PIN_RUN_STATUS >= 0; }

static uint32_t runTimeMs() { return (uint32_t)RUN_TIME_MINUTES * 60UL * 1000UL; }

static const uint32_t START_GRACE_MS = 20000;  // time allowed for the module to crank and report "running"

// True for a short window after we sent START and the engine hasn't reported running yet.
static bool startInProgress() {
  return runStartKnown && !engineRunning && (millis() - runStartedMs < START_GRACE_MS);
}

// Refresh engineRunning from the status input, or from our own timer.
static void updateEngineState() {
  uint32_t now = millis();
  if (runStatusWired()) {
    bool running = digitalRead(PIN_RUN_STATUS) == RUN_STATUS_ACTIVE_LEVEL;
    if (running && !engineRunning) {
      // Became running. If we didn't just start it (fob start, or running at boot),
      // we don't know the real start time, so no countdown.
      if (!startInProgress()) { runStartKnown = false; runStartedMs = now; }
    } else if (!running && engineRunning) {
      runStartKnown = false;                                   // engine stopped
    } else if (!running && runStartKnown && !startInProgress()) {
      runStartKnown = false;                                   // our start never took
    }
    engineRunning = running;
  } else {
    if (engineRunning && now - runStartedMs >= runTimeMs()) engineRunning = false;
  }
}

static uint16_t secondsRemaining() {
  if (!engineRunning || !runStartKnown) return 0;
  uint32_t elapsed = millis() - runStartedMs;
  if (elapsed >= runTimeMs()) return 0;
  return (uint16_t)((runTimeMs() - elapsed) / 1000UL);
}

static uint16_t secondsUntil(uint32_t atMs) {
  int32_t left = (int32_t)(atMs - millis());
  if (left <= 0) return 0;
  left /= 1000;
  return left > 0xFFFF ? 0xFFFF : (uint16_t)left;
}

// Status packet:
// [ver=1][flags][secsRemaining LE16][lastResult][commandSeq][hazard secs LE16][panic secs LE16]
static void buildStatus(uint8_t* p) {
  uint8_t flags = 0;
  if (engineRunning)    flags |= FLAG_RUNNING;
  if (runStatusWired()) flags |= FLAG_RUN_WIRED;
  if (lockKnown)        flags |= FLAG_LOCK_KNOWN;
  if (locked)           flags |= FLAG_LOCKED;
  if (hazardsOn)        flags |= FLAG_HAZARDS;
  if (panicOn)          flags |= FLAG_PANIC;
  if (alarmTriggered)   flags |= FLAG_ALARM;
  if (PIN_ALARM_INPUT >= 0) flags |= FLAG_ALARM_WIRED;
  uint16_t secs = secondsRemaining();
  uint16_t hz = hazardsOn ? secondsUntil(hazardsOffAtMs) : 0;
  uint16_t pn = panicOn ? secondsUntil(panicEndMs) : 0;
  p[0] = 1;
  p[1] = flags;
  p[2] = secs & 0xFF;
  p[3] = secs >> 8;
  p[4] = lastResult;
  p[5] = commandSeq;
  p[6] = hz & 0xFF; p[7] = hz >> 8;
  p[8] = pn & 0xFF; p[9] = pn >> 8;
}

static void lteSnapshotStatus(const uint8_t* p);   // EmberLTE.h

static void publishStatus(bool force) {
  uint8_t p[STATUS_LEN];
  buildStatus(p);
  if (!force && memcmp(p, lastStatusSent, sizeof(p)) == 0) return;
  memcpy(lastStatusSent, p, sizeof(p));
  lteSnapshotStatus(p);
  statusChar->setValue(p, sizeof(p));
  if (NimBLEDevice::getServer()->getConnectedCount() > 0) statusChar->notify();
}


// ---- Vehicle info: fuel level over OBD-II (read-only) ---------------------
//  Vehicle packet (must match CarProtocol.swift):
//  [ver=1][flags][fuel %][fuel age min LE16][FL FR RL RR tire psi*10 LE16 each][tire age min LE16]
//  [battery mV LE16][outside °C*10 signed LE16][cabin °C*10 signed LE16]
//  flags: bit0 fuel, bit1 tires, bit2 battery, bit3 outside temp, bit4 cabin temp known.
//  "Unknown" values are 0xFFFF. Older apps read only the bytes they know, so newer
//  fields are safely ignored by them.
static const uint8_t VFLAG_FUEL    = 0x01;
static const uint8_t VFLAG_TIRES   = 0x02;
static const uint8_t VFLAG_BATTERY = 0x04;
static const uint8_t VFLAG_OUTSIDE = 0x08;
static const uint8_t VFLAG_CABIN   = 0x10;
static const size_t  VEHICLE_LEN   = 21;

static int16_t  fuelPercent    = -1;      // -1 = no reading yet
static uint32_t fuelReadMs     = 0;
static uint32_t lastBusFrameMs = 0;       // last time we saw ANY traffic from the car
static uint32_t lastFuelAskMs  = 0;
static bool     obdReady       = false;
static int32_t  batteryMv      = -1;      // -1 = unknown
static uint32_t batteryObdMs   = 0;       // last OBD voltage answer (preferred while fresh)
static uint32_t lastBatteryAdcMs = 0;
static const int16_t TEMP_UNKNOWN = INT16_MIN;
static int16_t  outsideC10       = TEMP_UNKNOWN;  // car's outside sensor, °C × 10 (OBD-II PID 46)
static uint32_t outsideObdMs     = 0;
static int16_t  cabinC10         = TEMP_UNKNOWN;  // under-dash thermistor, °C × 10
static uint32_t lastCabinMs      = 0;
static uint8_t  lastVehicleSent[VEHICLE_LEN] = {0};

static uint16_t minutesSince(uint32_t ms) {
  uint32_t m = (millis() - ms) / 60000UL;
  return m > 0xFFFE ? 0xFFFE : (uint16_t)m;
}

static void buildVehicle(uint8_t* p) {
  memset(p, 0xFF, VEHICLE_LEN);
  p[0] = 1;
  p[1] = 0;
  p[2] = 0;
  if (fuelPercent >= 0) {
    p[1] |= VFLAG_FUEL;
    p[2] = (uint8_t)fuelPercent;
    uint16_t age = minutesSince(fuelReadMs);
    p[3] = age & 0xFF; p[4] = age >> 8;
  }
  // Tire pressures (p[5..12], p[13..14]) stay 0xFFFF until the Mazda-specific
  // request for them is known. The app shows "not set up yet" in that case.
  if (batteryMv > 0) {
    p[1] |= VFLAG_BATTERY;
    uint16_t mv = batteryMv > 0xFFFE ? 0xFFFE : (uint16_t)batteryMv;
    p[15] = mv & 0xFF; p[16] = mv >> 8;
  }
  // The car's outside reading is only current while the car is on; after
  // 15 minutes the app falls back to the local weather.
  if (outsideC10 != TEMP_UNKNOWN && millis() - outsideObdMs < 15UL * 60UL * 1000UL) {
    p[1] |= VFLAG_OUTSIDE;
    p[17] = (uint16_t)outsideC10 & 0xFF; p[18] = (uint16_t)outsideC10 >> 8;
  }
  if (cabinC10 != TEMP_UNKNOWN) {
    p[1] |= VFLAG_CABIN;
    p[19] = (uint16_t)cabinC10 & 0xFF; p[20] = (uint16_t)cabinC10 >> 8;
  }
}

static void publishVehicle(bool force);

/// Temperature from a 10k NTC thermistor below a 10k pull-up, in °C × 10.
/// Returns TEMP_UNKNOWN when nothing (or a short) is connected.
static int16_t ntcCelsius10(uint32_t pinMv) {
  if (pinMv < 60 || pinMv > 3240) return TEMP_UNKNOWN;          // open circuit or short
  double r = 10000.0 * pinMv / (3300.0 - pinMv);                 // thermistor resistance
  double invT = 1.0 / 298.15 + log(r / 10000.0) / CABIN_NTC_BETA;
  double c = 1.0 / invT - 273.15;
  if (c < -40 || c > 90) return TEMP_UNKNOWN;
  return (int16_t)lround(c * 10);
}

/// Reads the cabin thermistor every 30 s; republishes when it moves by 0.3 °C or more.
static void readCabinTemp() {
#if PIN_CABIN_NTC >= 0
  if (lastCabinMs != 0 && millis() - lastCabinMs < 30000UL) return;
  lastCabinMs = millis();
  uint32_t sum = 0;
  for (int i = 0; i < 8; i++) sum += analogReadMilliVolts(PIN_CABIN_NTC);
  int16_t c10 = ntcCelsius10(sum / 8);
  bool changed = (c10 == TEMP_UNKNOWN) != (cabinC10 == TEMP_UNKNOWN)
              || (c10 != TEMP_UNKNOWN && abs(c10 - cabinC10) >= 3);
  if (changed) { cabinC10 = c10; publishVehicle(false); }
#endif
}

/// Battery voltage from the resistor divider, if wired. Readings under 3 V mean
/// nothing is connected, so they're ignored.
static void readBatteryAdc() {
#if PIN_BATTERY_ADC >= 0
  if (lastBatteryAdcMs != 0 && millis() - lastBatteryAdcMs < 30000UL) return;
  lastBatteryAdcMs = millis();
  if (batteryObdMs != 0 && millis() - batteryObdMs < 120000UL) return;   // fresh OBD value wins
  uint32_t sum = 0;
  for (int i = 0; i < 8; i++) sum += analogReadMilliVolts(PIN_BATTERY_ADC);
  uint32_t pinMv = sum / 8;
  int32_t mv = (int32_t)(pinMv * (BATTERY_DIVIDER_TOP_K + BATTERY_DIVIDER_BOTTOM_K) / BATTERY_DIVIDER_BOTTOM_K);
  mv = mv * BATTERY_ADC_CAL_PERCENT / 100;
  if (mv < 3000) return;
  if (batteryMv < 0 || abs(mv - batteryMv) >= 50) { batteryMv = mv; publishVehicle(false); }
#endif
}

static void publishVehicle(bool force) {
  if (!vehicleChar) return;
  uint8_t p[VEHICLE_LEN];
  buildVehicle(p);
  if (!force && memcmp(p, lastVehicleSent, VEHICLE_LEN) == 0) return;
  memcpy(lastVehicleSent, p, VEHICLE_LEN);
  vehicleChar->setValue(p, VEHICLE_LEN);
  if (NimBLEDevice::getServer()->getConnectedCount() > 0) vehicleChar->notify();
}

// Decode one received CAN frame. Returns true if it was an answer we use.
// OBD-II answers (ID 0x7E8..0x7EF):
//   mode 01 PID 2F (fuel level):             [len][0x41][0x2F][A]    -> A*100/255 %
//   mode 01 PID 42 (control module voltage): [len][0x41][0x42][A][B] -> (A*256+B) mV
//   mode 01 PID 46 (outside air temperature): [len][0x41][0x46][A]    -> A-40 °C
static void dtcFrame(uint32_t id, const uint8_t* d, uint8_t len);
static void milStatus(uint8_t a);

static bool handleObdFrame(uint32_t id, const uint8_t* d, uint8_t len) {
  lastBusFrameMs = millis();
  if (id < 0x7E8 || id > 0x7EF || len < 2) return false;
  dtcFrame(id, d, len);                    // check-engine code answers (modes 03 / 04)
  if (len < 4 || d[1] != 0x41) return false;
  if (d[2] == 0x01) { milStatus(d[3]); return false; }   // check-engine light + code count
  if (d[2] == 0x2F) {
    fuelPercent = (int16_t)((d[3] * 100 + 127) / 255);
    fuelReadMs = millis();
    return true;
  }
  if (d[2] == 0x42 && len >= 5) {
    int32_t mv = (int32_t)d[3] * 256 + d[4];
    if (mv < 3000 || mv > 20000) return false;
    batteryMv = mv;
    batteryObdMs = millis();
    return true;
  }
  if (d[2] == 0x46) {
    outsideC10 = (int16_t)(((int)d[3] - 40) * 10);
    outsideObdMs = millis();
    return true;
  }
  return false;
}

static bool carAwake() {
  // Ask only while the car is clearly on: engine running, or the car's own
  // modules are already talking. Never wakes a parked car.
  return engineRunning || (lastBusFrameMs != 0 && millis() - lastBusFrameMs < 3000);
}

static void obdSetup() {
#if OBD_ENABLED
  twai_general_config_t g = TWAI_GENERAL_CONFIG_DEFAULT((gpio_num_t)PIN_CAN_TX, (gpio_num_t)PIN_CAN_RX, TWAI_MODE_NORMAL);
  g.tx_queue_len = 2;
  g.rx_queue_len = 16;
  twai_timing_config_t t = TWAI_TIMING_CONFIG_500KBITS();   // OBD-II on CAN (ISO 15765-4) runs at 500 kbit/s
  twai_filter_config_t f = TWAI_FILTER_CONFIG_ACCEPT_ALL();
  if (twai_driver_install(&g, &t, &f) == ESP_OK && twai_start() == ESP_OK) {
    obdReady = true;
    Serial.println("OBD-II reader ready");
  } else {
    Serial.println("OBD-II reader failed to start (check transceiver wiring)");
  }
#endif
}

static void dtcTick();

static void obdLoop() {
#if OBD_ENABLED
  if (!obdReady) return;
  twai_message_t m;
  while (twai_receive(&m, 0) == ESP_OK) {
    if (!m.extd && !m.rtr && handleObdFrame(m.identifier, m.data, m.data_length_code)) {
      publishVehicle(true);
    }
  }
  twai_status_info_t st;
  if (twai_get_status_info(&st) == ESP_OK) {
    if (st.state == TWAI_STATE_BUS_OFF) { twai_initiate_recovery(); return; }  // e.g. asked while nothing answered
    if (st.state == TWAI_STATE_STOPPED) { twai_start(); return; }              // recovery finished
  }
  dtcTick();
  if (carAwake() && millis() - lastFuelAskMs >= (uint32_t)FUEL_POLL_SECONDS * 1000UL) {
    lastFuelAskMs = millis();
    twai_message_t q = {};
    q.identifier = 0x7DF;                 // OBD-II functional "anyone who knows" request
    q.data_length_code = 8;
    // Take turns: fuel level, battery voltage, outside temperature.
    static const uint8_t pids[] = {0x2F, 0x42, 0x46};
    static uint8_t next = 0;
    const uint8_t pid = pids[next];
    next = (next + 1) % 3;
    const uint8_t req[8] = {0x02, 0x01, pid, 0x55, 0x55, 0x55, 0x55, 0x55};
    memcpy(q.data, req, 8);
    twai_transmit(&q, 0);
  }
#endif
}

// ---- Check-engine codes -------------------------------------------------------
//  Scan: mode 01 PID 01 (light on? how many codes) + mode 03 (stored codes) to
//  every engine-side module. Answers longer than one CAN frame use ISO-TP: we
//  send a "go ahead" flow-control frame and collect the rest.
//  Diag packet (DIAG characteristic, notify):
//    [ver=1][flags][count][light count][count × code, 2 bytes big-endian]
//    flags: bit0 have results, bit1 check-engine light on, bit2 more than 16 codes,
//           bit3 scanning now
//  A code's 2 bytes are the standard OBD-II form: top 2 bits = P/C/B/U, rest = digits.
static const uint8_t DTC_MAX = 16;
static const size_t  DIAG_LEN = 4 + DTC_MAX * 2;
static uint16_t dtcCodes[DTC_MAX];
static uint8_t  dtcCount = 0;
static bool     dtcHave = false, dtcTruncated = false, dtcScanning = false, milOn = false;
static uint8_t  milCount = 0;
static uint32_t dtcScanEndMs = 0;
static uint8_t  lastDiagSent[DIAG_LEN] = {0xEE};
// One multi-frame answer at a time (enough: modules answer one after another).
static struct { bool active; uint32_t id; uint16_t total, have; uint8_t buf[2 + DTC_MAX * 2 + 8]; uint8_t seq; } tp = {};

static void obdSend(uint32_t id, const uint8_t* d8) {
#if OBD_ENABLED
  twai_message_t m = {};
  m.identifier = id;
  m.data_length_code = 8;
  memcpy(m.data, d8, 8);
  twai_transmit(&m, 0);
#endif
}

static void publishDiag(bool force) {
  if (!diagChar) return;
  uint8_t p[DIAG_LEN];
  memset(p, 0, sizeof(p));
  p[0] = 1;
  p[1] = (dtcHave ? 0x01 : 0) | (milOn ? 0x02 : 0) | (dtcTruncated ? 0x04 : 0) | (dtcScanning ? 0x08 : 0);
  p[2] = dtcCount;
  p[3] = milCount;
  for (uint8_t i = 0; i < dtcCount; i++) { p[4 + 2 * i] = dtcCodes[i] >> 8; p[5 + 2 * i] = dtcCodes[i] & 0xFF; }
  size_t n = 4 + dtcCount * 2;
  if (!force && memcmp(p, lastDiagSent, DIAG_LEN) == 0) return;
  memcpy(lastDiagSent, p, DIAG_LEN);
  diagChar->setValue(p, n);
  if (NimBLEDevice::getServer()->getConnectedCount() > 0) diagChar->notify();
}

static void addCodes(const uint8_t* p, uint16_t n) {     // p = pairs of bytes
  for (uint16_t i = 0; i + 1 < n; i += 2) {
    uint16_t c = ((uint16_t)p[i] << 8) | p[i + 1];
    if (c == 0) continue;                                 // padding
    bool dup = false;
    for (uint8_t j = 0; j < dtcCount; j++) if (dtcCodes[j] == c) dup = true;
    if (dup) continue;
    if (dtcCount < DTC_MAX) dtcCodes[dtcCount++] = c; else dtcTruncated = true;
  }
}

// payload = [0x43][count][codes...]
static void mode03Answer(const uint8_t* pl, uint16_t n) {
  if (!dtcScanning || n < 2) return;
  addCodes(pl + 2, n - 2);
}

static void milStatus(uint8_t a) {
  milOn = a & 0x80;
  milCount = a & 0x7F;
}

static void dtcFrame(uint32_t id, const uint8_t* d, uint8_t len) {
  uint8_t pci = d[0] >> 4;
  if (pci == 0) {                                         // single frame
    uint8_t n = d[0] & 0x0F;
    if (n == 0 || n > len - 1) return;
    if (d[1] == 0x43) mode03Answer(d + 1, n);
    if (d[1] == 0x44) { dtcCount = 0; dtcTruncated = false; milOn = false; milCount = 0; dtcHave = true; publishDiag(false); }
  } else if (pci == 1 && len == 8 && d[2] == 0x43) {      // first frame of a long code list
    tp.active = true;
    tp.id = id;
    tp.total = ((uint16_t)(d[0] & 0x0F) << 8) | d[1];
    if (tp.total > sizeof(tp.buf)) tp.total = sizeof(tp.buf);   // keep what fits
    memcpy(tp.buf, d + 2, 6);
    tp.have = 6;
    tp.seq = 1;
    const uint8_t fc[8] = {0x30, 0x00, 0x00, 0x55, 0x55, 0x55, 0x55, 0x55};  // send the rest, no gaps
    obdSend(id - 8, fc);                                 // answer goes to that module's own address
  } else if (pci == 2 && tp.active && id == tp.id) {      // consecutive frame
    if ((d[0] & 0x0F) != (tp.seq & 0x0F)) { tp.active = false; return; }   // lost a frame
    tp.seq++;
    uint16_t take = tp.total - tp.have;
    if (take > 7) take = 7;
    if (take > len - 1) take = len - 1;
    memcpy(tp.buf + tp.have, d + 1, take);
    tp.have += take;
    if (tp.have >= tp.total) { tp.active = false; mode03Answer(tp.buf, tp.total); }
  }
}

static uint8_t dtcStartScan() {
#if OBD_ENABLED
  if (!obdReady) return RES_UNSUPPORTED;
  if (!carAwake()) return RES_CAR_OFF;
  dtcScanning = true;
  dtcCount = 0; dtcTruncated = false; tp.active = false;
  dtcScanEndMs = millis() + 2000;
  const uint8_t pid01[8] = {0x02, 0x01, 0x01, 0x55, 0x55, 0x55, 0x55, 0x55};
  const uint8_t mode03[8] = {0x01, 0x03, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55};
  obdSend(0x7DF, pid01);
  obdSend(0x7DF, mode03);
  publishDiag(false);
  return RES_OK;
#else
  return RES_UNSUPPORTED;
#endif
}

static uint8_t dtcClear() {
#if OBD_ENABLED
  if (!obdReady) return RES_UNSUPPORTED;
  if (!carAwake()) return RES_CAR_OFF;
  const uint8_t mode04[8] = {0x01, 0x04, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55};
  obdSend(0x7DF, mode04);                                // modules answer 0x44; see dtcFrame
  return RES_OK;
#else
  return RES_UNSUPPORTED;
#endif
}

static void dtcTick() {
  if (dtcScanning && (int32_t)(millis() - dtcScanEndMs) >= 0) {
    dtcScanning = false;
    dtcHave = true;
    tp.active = false;
    publishDiag(false);
  }
}

// ---- Hazard / panic timers and the alarm input ------------------------------
static void updateHazardsAndAlarm() {
  if (hazardsOn && secondsUntil(hazardsOffAtMs) == 0) { pulse(PIN_HAZARD); hazardsOn = false; }
  if (panicOn && secondsUntil(panicEndMs) == 0)       { pulse(PIN_PANIC);  panicOn = false; }
  if (PIN_ALARM_INPUT >= 0 && digitalRead(PIN_ALARM_INPUT) == ALARM_ACTIVE_LEVEL) alarmTriggered = true;
}

// ---- Optional LTE + GPS ------------------------------------------------------
#include "EmberLTE.h"

// ---- Command execution (runs in loop(), never inside a BLE callback) ------
static uint8_t execute(uint8_t cmd) {
  updateEngineState();
  switch (cmd) {
    case CMD_LOCK:
      if (PIN_LOCK < 0) return RES_UNSUPPORTED;
      pulse(PIN_LOCK);
      lockKnown = true; locked = true;
      return RES_OK;

    case CMD_UNLOCK:
      if (PIN_UNLOCK < 0) return RES_UNSUPPORTED;
      pulse(PIN_UNLOCK);
      lockKnown = true; locked = false;
      alarmTriggered = false;   // owner is back: clear the warning
      return RES_OK;

    case CMD_START:
      if (PIN_START < 0) return RES_UNSUPPORTED;
      // A second pulse would STOP a toggling module, so refuse while running or cranking.
      if (engineRunning || (runStatusWired() && startInProgress())) return RES_ALREADY_RUNNING;
      pulse(PIN_START);
      runStartedMs = millis();
      runStartKnown = true;
      if (!runStatusWired()) engineRunning = true;     // no feedback: assume it started
      return RES_OK;

    case CMD_STOP: {
      if (!engineRunning) return RES_NOT_RUNNING;
      int pin = PIN_STOP >= 0 ? PIN_STOP : PIN_START;  // toggle on START input if no dedicated STOP
      if (pin < 0) return RES_UNSUPPORTED;
      pulse(pin);
      if (!runStatusWired()) engineRunning = false;
      runStartKnown = false;
      return RES_OK;
    }

    case CMD_AUX1:
      if (PIN_AUX1 < 0) return RES_UNSUPPORTED;
      if (!engineRunning) return RES_NOT_RUNNING;
      pulse(PIN_AUX1);
      return RES_OK;

    case CMD_HAZARDS_ON:
      if (PIN_HAZARD < 0) return RES_UNSUPPORTED;
      if (!hazardsOn) { pulse(PIN_HAZARD); hazardsOn = true; }
      hazardsOffAtMs = millis() + (uint32_t)HAZARD_AUTO_OFF_MIN * 60000UL;  // (re)start the timer
      return RES_OK;

    case CMD_HAZARDS_OFF:
      if (PIN_HAZARD < 0) return RES_UNSUPPORTED;
      if (hazardsOn) { pulse(PIN_HAZARD); hazardsOn = false; }
      return RES_OK;

    case CMD_PANIC_ON:
      if (PIN_PANIC < 0) return RES_UNSUPPORTED;
      if (!panicOn) { pulse(PIN_PANIC); panicOn = true; }
      panicEndMs = millis() + (uint32_t)PANIC_SECONDS * 1000UL;
      return RES_OK;

    case CMD_PANIC_OFF:
      if (PIN_PANIC < 0) return RES_UNSUPPORTED;
      if (panicOn) { pulse(PIN_PANIC); panicOn = false; }
      return RES_OK;

    case CMD_ALARM_ACK:
      alarmTriggered = false;
      return RES_OK;

    case CMD_WALKAWAY_ON:
      if (PIN_LOCK < 0) return RES_UNSUPPORTED;
      walkAwayOn = true;
      return RES_OK;

    case CMD_DTC_SCAN:
      return dtcStartScan();

    case CMD_DTC_CLEAR:
      return dtcClear();

    case CMD_TRUNK:
      if (PIN_TRUNK < 0) return RES_UNSUPPORTED;
      pulse(PIN_TRUNK);
      return RES_OK;

    case CMD_WALKAWAY_OFF:
      walkAwayOn = false;
      awayPending = false;
      return RES_OK;

    default:
      return RES_BAD_FORMAT;
  }
}

// ---- Walk-away lock -----------------------------------------------------------
// Runs in loop(). Locks only if: the setting is on, the phone has been gone for
// WALK_AWAY_LOCK_SECONDS, the doors were last unlocked, and the engine is off.
static void checkWalkAway() {
  if (!awayPending || !walkAwayOn) return;
  if (millis() - disconnectedAtMs < (uint32_t)WALK_AWAY_LOCK_SECONDS * 1000UL) return;
  awayPending = false;
  updateEngineState();
  if (!lockKnown || locked || engineRunning || PIN_LOCK < 0) return;
  pulse(PIN_LOCK);
  lockKnown = true; locked = true;
  Serial.println("Walk-away lock: doors locked");
  publishStatus(true);
}

// ---- BLE callbacks ---------------------------------------------------------
class CommandCallbacks : public NimBLECharacteristicCallbacks {
  void onWrite(NimBLECharacteristic* c, NimBLEConnInfo& connInfo) override {
    QueuedCommand q = newQueued();
    NimBLEAttValue v = c->getValue();

    if (!connInfo.isEncrypted() || !connInfo.isAuthenticated()) {
      q.preResult = RES_BAD_AUTH;
    } else if ((int32_t)(lockoutUntilMs - millis()) > 0) {
      q.preResult = RES_LOCKED_OUT;
    } else if (v.size() != 1 + MAC_LEN && v.size() != 2 + MAC_LEN && v.size() != KEY_OP_LEN) {
      q.preResult = RES_BAD_FORMAT;
    } else {
      const uint8_t* d = v.data();
      q.cmd = d[0];
      uint8_t expected[MAC_LEN];
      bool ok = false;
      if (v.size() == 1 + MAC_LEN) {                       // owner: [cmd][mac]
        ok = computeMac(q.cmd, nonce, expected) && constantTimeEqual(expected, d + 1, MAC_LEN);
        q.slot = OWNER;
      } else if (v.size() == 2 + MAC_LEN) {                // family key: [cmd][slot][mac]
        uint8_t s = d[1];
        ok = s < GUEST_SLOTS && (guestUsed & (1 << s)) &&
             computeMac(q.cmd, nonce, expected, guestKeys[s]) && constantTimeEqual(expected, d + 2, MAC_LEN);
        q.slot = s;
      } else {                                             // key management, owner key only
        ok = (q.cmd == CMD_KEY_ADD || q.cmd == CMD_KEY_REMOVE) && d[1] < GUEST_SLOTS &&
             keyOpMac(nonce, d, expected) && constantTimeEqual(expected, d + 34, MAC_LEN);
        if (ok) {
          q.slot = OWNER;
          q.keySlot = d[1];
          uint8_t ks[32];
          keyStream(nonce, ks);
          for (int i = 0; i < 32; i++) q.key[i] = d[2 + i] ^ ks[i];
        }
      }
      if (ok && (q.cmd == CMD_KEY_ADD || q.cmd == CMD_KEY_REMOVE) && v.size() != KEY_OP_LEN) {
        q.preResult = RES_BAD_FORMAT;                      // key changes must use the key packet
      }
      if (ok) {
        badAuthCount = 0;
      } else {
        q.preResult = RES_BAD_AUTH;
        if (++badAuthCount >= MAX_BAD_AUTH) {
          badAuthCount = 0;
          lockoutUntilMs = millis() + LOCKOUT_SECONDS * 1000UL;
        }
      }
    }

    newChallenge();  // every challenge is single-use, success or not
    xQueueSend(cmdQueue, &q, 0);
  }
};

class ServerCallbacks : public NimBLEServerCallbacks {
  void onConnect(NimBLEServer* s, NimBLEConnInfo& connInfo) override {
    awayPending = false;              // phone is back: cancel any walk-away lock
    newChallenge();
    Serial.printf("Connected: %s\n", connInfo.getAddress().toString().c_str());
  }
  void onDisconnect(NimBLEServer* s, NimBLEConnInfo& connInfo, int reason) override {
    Serial.printf("Disconnected (reason %d)\n", reason);
    if (NimBLEDevice::getServer()->getConnectedCount() == 0) {
      disconnectedAtMs = millis();
      awayPending = true;             // checked in loop(): lock after WALK_AWAY_LOCK_SECONDS
    }
    newChallenge();
    NimBLEDevice::startAdvertising();
  }
  uint32_t onPassKeyDisplay() override {
    return EMBER_PASSKEY;
  }
  void onAuthenticationComplete(NimBLEConnInfo& connInfo) override {
    if (!connInfo.isEncrypted()) {
      Serial.println("Pairing failed — disconnecting");
      NimBLEDevice::getServer()->disconnect(connInfo.getConnHandle());
    } else {
      Serial.println("Link encrypted");
    }
  }
};

// Who may do what: family keys can't manage keys or clear codes.
static uint8_t runCommand(const QueuedCommand& q) {
  if (q.preResult != RES_NONE) return q.preResult;
  const bool owner = q.slot == OWNER;
  if (q.fromLte && (q.cmd == CMD_KEY_ADD || q.cmd == CMD_KEY_REMOVE)) return RES_BAD_FORMAT;  // Bluetooth only
  switch (q.cmd) {
    case CMD_KEY_ADD: {
      if (!owner) return RES_OWNER_ONLY;
      uint8_t any = 0;
      for (int i = 0; i < 32; i++) any |= q.key[i];
      if (!any) return RES_BAD_FORMAT;                   // never store an all-zero key
      storeGuestKey(q.keySlot, q.key);
      return RES_OK;
    }
    case CMD_KEY_REMOVE:
      if (!owner) return RES_OWNER_ONLY;
      storeGuestKey(q.keySlot, nullptr);
      return RES_OK;
    case CMD_DTC_CLEAR:
      if (!owner) return RES_OWNER_ONLY;
      break;
  }
  return execute(q.cmd);
}

// ---- Setup / loop ----------------------------------------------------------
void setup() {
  Serial.begin(115200);
  delay(200);
  Serial.println("\nEmber Bridge starting");

  // Outputs idle first, before anything else can happen.
  setOutputIdle(PIN_LOCK);
  setOutputIdle(PIN_UNLOCK);
  setOutputIdle(PIN_START);
  setOutputIdle(PIN_STOP);
  setOutputIdle(PIN_AUX1);
  setOutputIdle(PIN_TRUNK);
  setOutputIdle(PIN_HAZARD);
  setOutputIdle(PIN_PANIC);
  if (runStatusWired()) pinMode(PIN_RUN_STATUS, INPUT_PULLUP);
  if (PIN_ALARM_INPUT >= 0) pinMode(PIN_ALARM_INPUT, INPUT_PULLUP);

  if (!parseSecret(EMBER_SECRET_HEX, secretKey)) {
    Serial.println("ERROR: EMBER_SECRET_HEX in config.h is not 64 hex characters. Halting.");
    while (true) delay(1000);
  }
  if (EMBER_PASSKEY < 100000 || EMBER_PASSKEY > 999999) {
    Serial.println("ERROR: EMBER_PASSKEY must be 6 digits and not start with 0. Halting.");
    while (true) delay(1000);
  }
  if (EMBER_PASSKEY == 123456) {
    Serial.println("ERROR: EMBER_PASSKEY is still the example 123456. Pick your own in config.h. Halting.");
    while (true) delay(1000);
  }

  setCpuFrequencyMhz(80);  // saves power; BLE runs fine at 80 MHz

  cmdQueue = xQueueCreate(4, sizeof(QueuedCommand));
  loadGuestKeys();

  NimBLEDevice::init(EMBER_DEVICE_NAME);
  NimBLEDevice::setSecurityAuth(true, true, true);          // bonding, MITM protection, LE Secure Connections
  NimBLEDevice::setSecurityPasskey(EMBER_PASSKEY);
  NimBLEDevice::setSecurityIOCap(BLE_HS_IO_DISPLAY_ONLY);   // phone enters the passkey

  NimBLEServer* server = NimBLEDevice::createServer();
  server->setCallbacks(new ServerCallbacks());

  NimBLEService* svc = server->createService(SERVICE_UUID);

  challengeChar = svc->createCharacteristic(
      CHALLENGE_UUID,
      NIMBLE_PROPERTY::READ | NIMBLE_PROPERTY::READ_ENC | NIMBLE_PROPERTY::READ_AUTHEN);

  NimBLECharacteristic* commandChar = svc->createCharacteristic(
      COMMAND_UUID,
      NIMBLE_PROPERTY::WRITE | NIMBLE_PROPERTY::WRITE_ENC | NIMBLE_PROPERTY::WRITE_AUTHEN);
  commandChar->setCallbacks(new CommandCallbacks());

  statusChar = svc->createCharacteristic(
      STATUS_UUID,
      NIMBLE_PROPERTY::READ | NIMBLE_PROPERTY::READ_ENC | NIMBLE_PROPERTY::NOTIFY);

  vehicleChar = svc->createCharacteristic(
      VEHICLE_UUID,
      NIMBLE_PROPERTY::READ | NIMBLE_PROPERTY::READ_ENC | NIMBLE_PROPERTY::NOTIFY);

  diagChar = svc->createCharacteristic(
      DIAG_UUID,
      NIMBLE_PROPERTY::READ | NIMBLE_PROPERTY::READ_ENC | NIMBLE_PROPERTY::NOTIFY);

  svc->start();
  newChallenge();
  obdSetup();
  publishVehicle(true);
  publishDiag(true);
  lteSetup();
  updateEngineState();
  publishStatus(true);

  NimBLEAdvertising* adv = NimBLEDevice::getAdvertising();
  adv->addServiceUUID(SERVICE_UUID);

  // Scan response: name + this car's ID, so an app with several cars connects
  // to the right bridge. ID = first 8 bytes of HMAC(key, "EMBR-ID"); it reveals
  // nothing about the key. Layout: [0xFFFF test company ID]['E''M'][8-byte ID].
  uint8_t carId[8];
  hmacTrunc("EMBR-ID", nullptr, 0, nullptr, 0, carId, 8);
  std::string mfg("\xFF\xFF" "EM", 4);
  mfg.append((const char*)carId, 8);
  NimBLEAdvertisementData scanData;
  scanData.setName(EMBER_DEVICE_NAME);
  scanData.setManufacturerData(mfg);
  adv->setScanResponseData(scanData);
  // Advertise every 200-300 ms instead of the fast default: noticeably less
  // standby power, and the phone still reconnects in well under a second.
  adv->setMinInterval(320);   // units of 0.625 ms
  adv->setMaxInterval(480);
  adv->start();

  Serial.println("Advertising. Waiting for the app.");
}

void loop() {
  QueuedCommand q;
  if (xQueueReceive(cmdQueue, &q, pdMS_TO_TICKS(250)) == pdTRUE) {
    lastResult = runCommand(q);
    commandSeq++;
    if (q.fromLte) lteRecordAck(q.nonce, lastResult);
    Serial.printf("Command 0x%02X -> result %u\n", q.cmd, lastResult);
    updateEngineState();
    publishStatus(true);
  }

  obdLoop();
  readBatteryAdc();
  readCabinTemp();

  static uint32_t lastTick = 0;
  if (millis() - lastTick >= 1000) {
    lastTick = millis();
    updateEngineState();
    updateHazardsAndAlarm();
    checkWalkAway();
    publishStatus(false);  // only notifies when something changed (e.g. countdown)
    publishVehicle(false); // e.g. "updated N min ago" ticking over
  }
}
