# Automated Water Boiler

An ESP32-based automated water boiling and storage system integrated with Home Assistant through MQTT. The system fills a kettle, boils water during configured off-peak electricity periods, allows it to cool, and transfers it to a glass storage tank when authorized.

Home Assistant acts as the central controller, managing the operating schedule, cycle limits, cooling period and authorization of individual operations. The ESP32 handles the physical equipment, water-level checks, MQTT communication and deep sleep between operations.

## Features

- Automated kettle filling using a solenoid valve.
- Servo-operated kettle switch and configurable boiling duration in firmware.
- Transfer of cooled water to a glass storage tank using a pump.
- Water-level monitoring for both the kettle and the storage tank.
- Configurable off-peak schedules, cooling duration and retry duration in Home Assistant.
- Separate cycle limits for weekday and weekend off-peak windows.
- MQTT request/response authorization with unique request IDs and short-lived boiling permissions.
- ESP32 deep sleep between operations, with dynamic retry intervals supplied by Home Assistant.
- MQTT-based leak detection and emergency shutdown while the ESP32 is connected.
- Automatic discovery of controller state, operation status and cycle count in Home Assistant.
- Remote diagnostic logging with seven-day rolling retention in Home Assistant.
- Firmware dry-run mode for testing without operating the pump, valve or servo.

## System architecture

```mermaid
flowchart LR
    HA[Home Assistant<br/>Schedule, cooling state and cycle limits]
    MQTT[MQTT broker]
    ESP[ESP32 controller]
    V[Solenoid valve]
    K[Kettle and servo switch]
    P[Transfer pump]
    T[Glass storage tank]
    S[Water-level sensors]
    L[External leak sensor]
    F[Home Assistant log file]
    HA <-->|Requests and authorizations| MQTT
    MQTT <-->|Requests, responses and status| ESP
    ESP --> V
    ESP --> K
    ESP --> P
    V --> K
    K --> P --> T
    S --> ESP
    L --> MQTT
    MQTT -->|Diagnostic messages| HA
    HA --> F
```

## Hardware

The firmware targets the `esp32dev` board using the Arduino framework. The hardware setup uses an ESP32, servo motor, water pump, solenoid valve, kettle, glass storage tank and two water-level sensors. A separate MQTT-connected leak sensor can trigger emergency shutdown.

### GPIO assignments

| GPIO | Component | Firmware behavior |
| --- | --- | --- |
| 4 | Servo motor | Operates the kettle switch |
| 13 | Solenoid valve | HIGH activates filling; LOW deactivates |
| 14 | Water pump | HIGH activates transfer; LOW deactivates |
| 25 | Kettle water-level sensor | LOW indicates full |
| 26 | Glass tank water-level sensor | LOW indicates full |

The table describes the firmware's expected logic levels, not a wiring diagram. Use suitable drivers, electrical isolation, power supplies and independent protection appropriate to the actual equipment. Do not connect mains loads or inductive loads directly to ESP32 GPIOs.

### Firmware timing parameters

| Parameter | Current value |
| --- | ---: |
| Pump timeout | 120 seconds |
| Solenoid filling timeout | 65 seconds |
| Boiling period | 500 seconds |
| Maximum accepted sleep duration | 10,800 seconds (3 hours) |
| MQTT authorization response timeout | 10 seconds |

The pump and valve timeouts and boiling period are defined in `src/main.cpp`. Cooling and retry intervals are obtained from Home Assistant. The firmware uses a fixed UTC−06:00 offset for NTP local time; Home Assistant's local time zone governs the off-peak schedule. Authorization deadlines are exchanged as Unix timestamps.

## Operating sequence

1. The ESP32 wakes from deep sleep, initializes the hardware, connects to Wi-Fi and MQTT, publishes discovery messages, and synchronizes time using NTP.
2. It sends a `wake` request to Home Assistant. A `WAIT` response causes it to sleep for the supplied retry interval. A `TRANSFER` response permits an attempt to move cooled water to the storage tank. `READY` and `READY_SKIP_TRANSFER` skip the pump because no pending transfer is authorized.
3. After an authorized transfer attempt, the ESP32 sends `transfer_done`. Home Assistant must respond with `READY` before the firmware proceeds. Completion indicates the attempt ended, not necessarily that water was successfully transferred.
4. If the storage tank is full, the ESP32 returns to sleep. Otherwise, it sends a `cycle` request to Home Assistant.
5. Home Assistant approves a new cycle only when the operating state, off-peak window, cycle limit and request checks permit it. The ESP32 fills the kettle, checks its water-level sensor and rechecks the authorization expiry and remaining off-peak time before heating.
6. The servo operates the kettle switch, and the firmware waits for the configured boiling period before issuing the switch-off command.
7. The ESP32 sends `boil_finished` with the original cycle request ID. Home Assistant establishes the cooling deadline and returns `COOLING` with a sleep duration. The ESP32 sleeps until its next wake.
8. Home Assistant may authorize the transfer after cooling completes, even if the off-peak window has ended. New heating cycles still require off-peak authorization.

A leak notification received over MQTT while the ESP32 is awake triggers shutdown and disables timer-based wake-up. A physical reset or power cycle is needed to restart it. A sleeping or disconnected ESP32 cannot process a live MQTT message.

## MQTT integration

| Topic | Publisher | Purpose |
| --- | --- | --- |
| `waterboiler/request` | ESP32 | JSON requests for authorization or state transitions |
| `waterboiler/authorization` | Home Assistant | JSON responses correlated by request ID |
| `waterboiler/controllerstate` | ESP32 | Controller state, such as Active, Asleep or Shutdown (retained) |
| `waterboiler/operationstatus` | ESP32 | Current operation or error status (retained) |
| `waterboiler/cyclecounter` | Home Assistant | Cycle count for the active off-peak window (retained) |
| `waterboiler/log` | ESP32 | Diagnostic log messages (not retained) |
| `mbr/bedside/leak` | External leak sensor | Payload `ON` triggers emergency shutdown when received |
| `homeassistant/sensor/waterboiler_*/config` | ESP32 | MQTT discovery for the three status sensors (retained) |

The Home Assistant MQTT discovery device is named **Automated Water Boiling System** and exposes Controller State, Operation Status and Cycle Counter sensors.

### Authorization protocol

Example request:

```json
{"request_id":"example_001","action":"wake"}
```

Example response when the next off-peak window begins in 15 minutes:

```json
{"request_id":"example_001","decision":"WAIT","retry_seconds":900}
```

| Request action | Expected response | Meaning |
| --- | --- | --- |
| `wake` | `WAIT`, `TRANSFER`, `READY`, `READY_SKIP_TRANSFER` | Determine whether to sleep, transfer or consider a new cycle |
| `transfer_done` | `READY`, `WAIT` | Confirm the completion of a transfer attempt |
| `cycle` | `APPROVED`, `DENIED`, `MAX_CYCLES_REACHED` | Authorize or reject the next boiling cycle |
| `boil_finished` | `COOLING`, `WAIT` | Establish the cooling deadline after boiling |

An `APPROVED` response includes `expires_at` and `window_end` as Unix timestamps. A `boil_finished` request includes `cycle_request_id`, and a `COOLING` response includes `sleep_seconds`. The ESP32 ignores authorization responses whose request ID does not match the pending request. Request and response messages must not be retained.

## Getting started

### 1. Build the ESP32 firmware

Install [Visual Studio Code](https://code.visualstudio.com/) with the [PlatformIO IDE extension](https://platformio.org/install/ide?install=vscode), or install PlatformIO Core.

Clone the repository:

```bash
git clone https://github.com/dan2thi/AutomatedWaterBoiler.git
cd AutomatedWaterBoiler
```

Create a local copy of `include/connection_secrets.h` named `include/connection_secrets_actual.h`. Enter the Wi-Fi SSID, password, MQTT broker address, port, username and password. Adjust the template's fixed-length credential arrays to fit your values (including the terminating null character), or use unsized character arrays. The actual credentials file is excluded by `.gitignore` and must not be committed.

The following dependencies are declared in `platformio.ini` and are installed by PlatformIO:

| Library | Version constraint |
| --- | --- |
| ESP32Servo | `^3.0.5` |
| PubSubClient | `^2.8` |
| ArduinoJson | `^7.4.2` |

The current configuration uses `COM5` for upload and monitoring. Change or remove those port settings to match your computer. Set `ENABLE_ACTUATORS = false` in `src/main.cpp` before the initial build and keep actuator power disconnected for testing.

```bash
pio run
pio run --target upload
pio device monitor
```

The serial monitor runs at 115200 baud. Configure Home Assistant before expecting the full operating sequence to work.

### 2. Set up Home Assistant and MQTT

Install and configure [Home Assistant](https://www.home-assistant.io/installation/) with an MQTT broker and the [MQTT integration](https://www.home-assistant.io/integrations/mqtt/). Enable MQTT discovery and use broker credentials that have the required topic permissions. Keep the broker on a trusted network and use appropriate access controls; the current firmware uses a plain `WiFiClient`, not MQTT over TLS.

### 3. Create the Home Assistant helpers

Create the following helpers with exactly these entity IDs, or adjust the automation templates to match your installation.

| Entity ID | Type | Purpose / example value |
| --- | --- | --- |
| `input_datetime.weekday_off_peak_start` | Time only | 22:00 |
| `input_datetime.weekday_off_peak_end` | Time only | 07:00 |
| `input_datetime.weekend_off_peak_end` | Time only | 21:00 |
| `input_datetime.sunday_off_peak_start` | Time only | 09:00 |
| `input_number.water_boiler_cooling_duration` | Number (seconds) | 10,800; set range within 1–10,800 |
| `input_number.water_boiler_retry_duration` | Number (seconds) | 900 or 10,800; set range within 1–10,800 |
| `input_number.water_boiler_cycle_count` | Number (integer) | 0–8, step 1 |
| `input_datetime.water_boiler_cooling_until` | Date and time | Cooling deadline (managed by automation) |
| `input_text.water_boiler_phase` | Text | `ready` or `cooling` |
| `input_text.water_boiler_window_id` | Text | Current window identifier |
| `input_text.water_boiler_final_transfer_window` | Text | Window in which the final transfer was completed |
| `input_text.water_boiler_last_request` | Text | Last approved cycle request ID |

For a verified cold, idle system, initialize the phase to `ready`, the cycle count to `0`, and the window tracking fields to `none` before the first supervised test. Do not reset state or clear a cooling deadline on a running or recently heated system. A pending heating or unconfirmed cooling cycle must be investigated before manually recovering the state.

### 4. Install the central controller automation

Import the project-specific `automation.yaml` into Home Assistant. If it contains a single automation mapping, paste it into a new automation's YAML editor. If it contains a list of automations, merge those entries into your existing `automations.yaml` file. Do not overwrite unrelated Home Assistant automations.

The **Water Boiler - Central Controller** automation handles all four request actions and maintains the cooling state and cycle counter. Configure it in queued mode to serialize requests.

The following example schedule is based on the project's current configuration. Change it to match your own electricity tariff and Home Assistant time zone.

| Off-peak period | Start | End | Maximum cycles per window |
| --- | --- | --- | ---: |
| Weekday nights (Monday–Thursday starts) | 22:00 | 07:00 next day | 4 |
| Friday–Saturday | Friday 22:00 | Saturday 21:00 | 8 |
| Sunday | Sunday 09:00 | Sunday 21:00 | 8 |

The intended scheduling behavior is to cap the retry sleep at the time remaining until the next off-peak start when the system is otherwise ready. For example, at Sunday 07:45 with a three-hour retry setting, Home Assistant should return a retry duration of 4,500 seconds to reach the 09:00 start. Cooling takes priority over starting a new cycle. Validate this behavior with the installed automation and actual firmware before operating the equipment.

## Remote logging and rolling retention

The ESP32 writes diagnostic messages to the serial monitor and publishes queued remote log lines to `waterboiler/log`. Home Assistant appends those messages to:

```text
/config/waterboiler_logs/esp32.log
```

### 1. Create the logging directory

Run these commands in the Home Assistant Terminal:

```bash
mkdir -p /config/waterboiler_logs
touch /config/waterboiler_logs/esp32.log
```

### 2. Configure file access and the cleanup command

Merge the project-specific entries from `configuration.yaml` into your existing Home Assistant configuration. Do not duplicate top-level sections or replace unrelated configuration.

```yaml
homeassistant:
  allowlist_external_dirs:
    - /config/waterboiler_logs

shell_command:
  rotate_waterboiler_log: "sh /config/waterboiler_logs/rotate.sh"
```

Validate the configuration and restart Home Assistant Core after adding these settings.

### 3. Configure the File integration

Add the [File integration](https://www.home-assistant.io/integrations/file/) from Settings → Devices & services and choose **Set up a notification service**. Set the file path to `/config/waterboiler_logs/esp32.log` and disable its automatic timestamp option. Find the resulting `notify` entity ID and use it in the logging automation below.

```yaml
alias: Water Boiler - ESP32 Logging
triggers:
  - trigger: mqtt
    topic: waterboiler/log
conditions: []
actions:
  - action: notify.send_message
    target:
      entity_id: notify.water_boiler_esp32_log # Replace with the actual entity ID
    data:
      message: >-
        {{ now().strftime('%Y-%m-%d | %H:%M:%S') }}
        {{ trigger.payload }}
mode: queued
max: 100
```

Use the existing logging automation if already present; do not create a duplicate. Log timestamps use Home Assistant local time in `YYYY-MM-DD | HH:mm:ss` (24-hour) format.

```text
2026-12-10 | 11:07:57 MQTT connected
2026-12-10 | 11:08:03 Response for {wake} request: WAIT
2026-12-10 | 11:08:03 Reporting operation state: Cooling Water
```

### 4. Configure seven-day rolling log cleanup

Create `/config/waterboiler_logs/rotate.sh` with the following script, or copy the equivalent script from the repository if supplied:

```sh
#!/bin/sh
set -eu

LOG="/config/waterboiler_logs/esp32.log"
[ -f "$LOG" ] || exit 0

CUTOFF=$(date -d "@$(($(date +%s) - 604800))" '+%Y-%m-%d | %H:%M:%S')
TEMP=$(mktemp "${LOG}.XXXXXX")
trap 'rm -f "$TEMP"' EXIT

awk -v cutoff="$CUTOFF" '
    /^[0-9][0-9][0-9][0-9]-/ {
        keep = (substr($0, 1, 21) >= cutoff)
    }
    keep { print }
' "$LOG" > "$TEMP"

cat "$TEMP" > "$LOG"
```

The script assumes that the log entries and shell environment use the same local time zone and that the installed `date` command supports the shown syntax. Older entries in a different timestamp format are not reliably supported. Back up the log before the first run.

Add the following automation if it is not already included in `automation.yaml`:

```yaml
alias: Water Boiler - Rolling Log Cleanup
triggers:
  - trigger: time
    at: "00:00:00"
  - trigger: homeassistant
    event: start
conditions: []
actions:
  - action: shell_command.rotate_waterboiler_log
mode: single
```

This keeps the same file path and removes entries older than seven days at midnight and on Home Assistant startup. Between cleanups, the log may temporarily contain almost eight days of data. Retention is time-based, not a hard size limit. The current script rewrites the file; an overlapping append may be lost. For lossless retention, coordinate writing and cleanup with a shared lock or use a logging backend with built-in rotation.

To manually test, temporarily disable the logging automation, back up the file, run `shell_command.rotate_waterboiler_log` from Home Assistant Tools → Actions, verify the remaining entries, and re-enable logging. Delete the backup after verifying the result.

### Monitoring logs

```bash
# Follow new messages
tail -n 100 -F /config/waterboiler_logs/esp32.log

# Inspect the oldest remaining messages
head -n 10 /config/waterboiler_logs/esp32.log

# Check storage usage
ls -lh /config/waterboiler_logs/esp32.log
```

## Repository structure

```text
AutomatedWaterBoiler/
├── include/
│   ├── connection_secrets.h           # Wi-Fi and MQTT credential template
│   └── connection_util.h              # MQTT and utility declarations
├── src/
│   ├── main.cpp                       # Hardware control and operational logic
│   └── connection_util.cpp            # Wi-Fi, MQTT, discovery and remote logging
├── hass_resources/
│   ├── automations/
│   │   ├── central_controller.yaml    # Central authorization and scheduling
│   │   ├── rolling_log_cleanup.yaml   # Automatic seven-day log retention
│   │   ├── save_esp32_logs.yaml        # MQTT-based ESP32 log collection
│   │   └── shutdown_when_leak_detected.yaml
│   │                                  # Emergency leak detection automation
│   ├── waterboiler_logs/
│   │   └── rotate.sh                  # Rolling log cleanup script
│   └── configuration.yaml             # Home Assistant configuration
├── lib/                               # PlatformIO local libraries
├── test/                              # Test directory and legacy firmware
├── .vscode/                           # Visual Studio Code settings
├── .gitignore                         # Git exclusion rules
├── .gitignore.optional                # Optional Git exclusion rules
├── platformio.ini                     # ESP32 board and build configuration
└── README.md                          # Project documentation
```

`waterboiler_logs/rotate.sh` should also be version-controlled if maintained as a separate deployment script. Do not commit generated log files, local backups, broker credentials or an unredacted Home Assistant configuration. The `connection_secrets_actual.h` file is created locally and is not tracked.

## Testing and troubleshooting

| Symptom | Checks |
| --- | --- |
| ESP32 does not wake at the next off-peak start | Check Home Assistant's next-window calculation, returned `retry_seconds` and the ESP32's logged sleep duration. |
| Controller repeatedly reports `WAIT` | Inspect the phase and cooling deadline; verify that the `boil_finished` request was acknowledged. |
| Cycle is denied or maximum cycles reached | Check local time, current window ID, remaining time, cycle count and Home Assistant automation traces. |
| Kettle does not fill | With power isolated, check the sensor logic, valve, supply and configured timeout. |
| Log file is not being written | Check the MQTT topic, logging automation, File notify entity and `allowlist_external_dirs`. |
| Cleanup action is missing | Verify the shell command is configured and Home Assistant Core has been restarted. |
| Unexpected error after cycle approval | Inspect both logs and the persisted cooling state. An aborted cycle can leave the controller in `cooling` with a far-future deadline until it is safely recovered. |

Before live operation, test off-peak boundaries (especially Sunday morning), full tanks, incomplete filling, communication loss, expired authorization, interrupted cooling, leak notifications and log cleanup. A dry run still changes Home Assistant's state and may wait for the configured boiling duration; use an isolated test configuration or deliberately reset only a verified cold test system afterward.

## Safety and limitations

> [!WARNING]
> This is a DIY automation project involving water, heated equipment and potentially mains electricity. The software is not a certified safety controller. Do not rely on MQTT, a servo position, water-level readings or Home Assistant alone to prevent overheating, dry boiling, flooding or electrical hazards.

- The committed firmware currently sets `ENABLE_ACTUATORS = true`. Change it to `false` for initial testing and isolate actuator power. Enable live operation only after verifying the actual hardware and protections.
- Use independent hardware protections, including thermal cutoffs, dry-boil protection, overflow/leak protection and an independently effective means of disconnecting power. Verify that the pump, valve and heating equipment remain safe during boot, reset, network loss and deep sleep.
- The leak subscription is effective only while the ESP32 is connected and processing MQTT; it is not a continuous safety monitor during deep sleep.
- The firmware checks water level and authorization before starting the timed boiling operation, but it does not directly measure water temperature or confirm that the kettle has actually switched off. Cooling is time-based, and a transfer attempt does not prove that water moved.
- MQTT diagnostic messages use a small in-memory queue and non-retained publication; logs can be lost during disconnection or queue overflow.
- Cycle authorization is not an indication that heating completed successfully. A failed or interrupted cycle may require supervised recovery of Home Assistant state. Never bypass cooling simply to clear a fault.

## References

- [PlatformIO ESP32 development platform](https://docs.platformio.org/en/latest/platforms/espressif32.html)
- [Home Assistant MQTT integration](https://www.home-assistant.io/integrations/mqtt/)
- [Home Assistant File integration](https://www.home-assistant.io/integrations/file/)
- [Home Assistant Shell Command integration](https://www.home-assistant.io/integrations/shell_command/)
