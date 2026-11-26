#pragma once
// Line-based USB serial console (115200 baud) for provisioning and bench tests.
//
//   help                         list commands
//   wifi "<ssid>" "<password>"   store Wi-Fi credentials in NVS and reboot
//   wifi clear                   forget credentials (AP fallback)
//   ip | status                  network / wallbox status
//   json {..cmd frame..}         run a protocol-v1 command, print the ack
//   rfid ok|deny                 simulate a card at the reader
//   grid on|off                  simulate household AC present / lost
//   fault <CODE> on|off          simulate a fault (VOLTAGE_SENSOR, …)
//   clear                        clear simulated + latched faults
//   load <amps>                  simulated vehicle current demand
//   net off <seconds>            make the API unreachable (comm-loss test)
//   card add [label]             enroll the next presented card (authorization list, NVS)
//   card list | card del <i> | card clear
//   reboot

#include <Arduino.h>

class WallboxController;
class WifiManager;
struct SimulationHooks;
class ApiServer;

class SerialConsole {
 public:
  SerialConsole(WallboxController& wb, WifiManager& wifi, ApiServer& api, SimulationHooks* sim)
      : wb_(wb), wifi_(wifi), api_(api), sim_(sim) {}
  void loop();

 private:
  void execute(String line);
  void backupExport();
  void backupImport(const String& line);
  WallboxController& wb_;
  WifiManager& wifi_;
  ApiServer& api_;
  SimulationHooks* sim_;
  String buf_;
};
