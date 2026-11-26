# Arduino Libraries

The firmware was built against the following library versions (taken from the
`library.properties` files of the original development machine). All of them are
available from the Arduino IDE **Library Manager**, so the library sources are not
vendored in this repository.

| Library | Version | Notes |
|---|---|---|
| ArduinoJson | 7.4.3 | |
| Async TCP | 3.5.0 | dependency of ESP Async WebServer |
| ESP Async WebServer | 3.12.1 | |
| LovyanGFX | 1.2.31 | TFT driver |
| MFRC522 | 1.4.12 | RFID reader |

Bundled with the ESP32 core (no install needed): WiFi, Preferences, HTTPClient,
NetworkClientSecure, ESPmDNS, SPI.

Board package: **esp32 by Espressif Systems 3.3.12**.
