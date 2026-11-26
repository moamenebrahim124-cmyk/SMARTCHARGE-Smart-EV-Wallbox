Task: Upgrade the Existing EV Wallbox App with an AI Copilot and Electric Vehicle Charging UI

Role

Act as a Senior AI Engineer, Full-Stack Developer, Embedded Systems Engineer, and UI/UX Designer specializing in EV charging systems.

Objective

Upgrade my existing ESP32 EV Wallbox application by adding a genuinely useful AI-Powered EV Charging Copilot. The feature must go beyond basic analytics and prediction. It should understand user requests, plan charging schedules, interact with available system tools, simulate scenarios, explain faults, and execute only explicitly authorized and safety-validated actions.

The application must clearly communicate that this is an electric vehicle charging system, not a generic smart-home dashboard.

1. Inspect the Existing Project First

Before changing anything:

- Inspect the existing frontend, backend, database, authentication, ESP32 communication protocol, and deployment configuration.
- Identify the current stack and reuse it wherever practical.
- Review the existing charging controls, telemetry, RFID authorization, relay/contactor logic, and energy calculations.
- Identify which functions actually work and which are placeholders.
- Create a concise implementation plan based on the existing codebase.

Do not rebuild the application from scratch or remove working functionality without a clear technical reason.

2. EV Charging Visual Design

Use the uploaded reference screenshot as visual inspiration for the charging interface.

Design a polished, modern EV charging dashboard with:

- A realistic electric car actively connected to a wallbox charging cable.
- A prominent charging status, battery percentage, charging power, current, voltage, session duration, and energy delivered.
- A live charging animation or progress indicator where supported by actual data.
- A clear wallbox status: Connected, Ready, Charging, Paused, Fault, or Offline.
- A charging-session history and energy/cost summary.
- A responsive mobile-first layout consistent with the existing application.
- A premium dark theme with restrained electric-green or cyan accents, subtle lighting, and clean typography.

Image requirements

Use the uploaded image as a design reference, not as a screenshot to display unchanged.

Create or source a suitable EV charging visual asset showing a recognizable electric car connected to a charger. Integrate it into the actual application UI, preferably in the main dashboard or charging-status hero section.

The image must:

- Make the EV charging purpose immediately obvious.
- Fit the existing layout on mobile and desktop.
- Have an appropriate aspect ratio and responsive sizing.
- Avoid obstructing real telemetry, buttons, or status information.
- Be optimized for reasonable loading performance.

Do not use an unrelated generic vehicle image or fabricate telemetry inside the image. Keep live values as real UI elements overlaid around the visual.

If the supplied reference image contains multiple phone mockups, recreate the relevant design in the real app instead of embedding the entire screenshot as a static page.

3. Build the AI Charging Copilot

Add a dedicated AI Assistant screen or dashboard panel that allows natural-language interaction.

Example user requests:

- "I need my car ready by 7 AM tomorrow."
- "Explain why charging stopped."
- "Estimate the cost of my last charging session."
- "Simulate what happens if the house load increases."
- "Why is the current reading non-zero when no vehicle is charging?"
- "Show me the safest available charging schedule based on my configured load limit."

The assistant should:

1. Interpret the user's request.
2. Retrieve relevant, available telemetry and session history.
3. Identify missing or unreliable data.
4. Use approved backend tools to inspect the system or simulate scenarios.
5. Generate an explainable recommendation.
6. Show the proposed action and its consequences.
7. Request confirmation for actions requiring user approval.
8. Execute only authorized, validated actions through the existing application architecture.
9. Verify the result and report success or failure based on actual device/backend feedback.

Do not present a scripted chatbot or static mock responses as a functioning AI feature.

4. Tool-Using Agent Architecture

Implement the agent on the backend, not as a large model running on the ESP32.

Where appropriate, provide controlled tools such as:

- "get_wallbox_status"
- "get_live_telemetry"
- "get_charging_history"
- "estimate_session_cost"
- "simulate_house_load"
- "generate_charging_schedule"
- "explain_fault"
- "request_charging_action"

Use the existing LLM provider or recommend a suitable provider after inspecting the codebase. Keep API keys on the backend, use environment variables, validate tool inputs, enforce authentication and authorization, and implement sensible timeouts and error handling.

The agent must not invent readings, prices, charging status, successful actions, or historical events. If data is unavailable, it must say so clearly.

5. Digital Twin and What-If Simulation

Add a useful simulation feature that lets users explore scenarios before applying a charging plan.

Examples:

- Increasing household demand.
- Changing the desired ready-by time.
- Changing the configured household current limit.
- Losing internet connectivity.
- Receiving an implausible sensor reading.
- Comparing a proposed schedule against a simple baseline schedule.

Display the simulated load, estimated charging windows, potential interruptions, and any constraint violations.

Clearly label simulated results as simulations. Never present simulated values as real hardware measurements.

6. Autonomous Diagnostics

Implement structured diagnostic reasoning using real telemetry and explicit rules.

Examples:

- Detect non-zero current during a verified no-load condition.
- Detect implausible or stale sensor readings.
- Explain why charging is paused.
- Detect disagreement between the commanded contactor state and observed electrical behavior, where the available sensors support that conclusion.
- Recommend specific verification steps and classify findings by confidence.

Use deterministic checks for known electrical faults. AI may explain the results and organize troubleshooting, but must not replace hardware protection or deterministic safety logic.

7. Safe Charging and Command Authority

Safety requirements are mandatory:

- Hardware protection and the ESP32's local safety logic always take priority.
- The AI, backend, and mobile application must never bypass local limits or directly energize the contactor outside the existing validated control path.
- Cloud recommendations may restrict charging further but must never relax a local safety limit.
- Reject expired, malformed, unauthorized, or contradictory commands.
- Require owner authorization and confirmation for appropriate remote charging actions.
- If connectivity is lost, the ESP32 must continue using its local validated control logic.
- Never automatically restart charging after a safety fault without the required validation and authorization.
- Clearly indicate when a reading is unavailable, stale, simulated, or uncalibrated.

Do not claim compliance with EV charging safety standards unless the existing hardware and implementation have actually been verified.

8. Data and Scheduling

Use actual available telemetry and session data.

For scheduling:

- Respect the configured household current limit and other existing validated constraints.
- Account for the desired ready-by time and requested energy when those inputs are available.
- Begin with a transparent statistical baseline.
- Add a forecasting model only if sufficient clean data exists and it outperforms the baseline in chronological evaluation.
- Keep the scheduler deterministic and independently validated.
- Do not claim that shifting charging to a different time reduces Egypt's residential electricity tariff unless the applicable tariff rules establish that benefit.

9. Testing and Acceptance Criteria

Implement and run tests for:

- Existing functionality remains intact.
- Mobile and desktop layout responsiveness.
- AI tool calls with valid and invalid inputs.
- Missing, stale, and inconsistent telemetry.
- Unauthorized and malformed charging requests.
- Backend/API timeouts and offline operation.
- Simulation outputs being clearly distinguished from real measurements.
- No AI action bypassing local safety limits.
- The EV charging image and status interface rendering correctly.
- Accurate reporting of action success or failure.

Do not fabricate test results. Report which tests were actually executed and which still require hardware testing.

10. Implementation Workflow

Work in phases:

1. Inspect the project and report the existing architecture.
2. Propose the implementation plan and identify required external services.
3. Implement the EV charging dashboard and integrate the visual asset.
4. Implement the backend AI agent and its restricted tools.
5. Implement the Digital Twin simulation and diagnostics.
6. Integrate with the existing ESP32 and mobile application without breaking working functionality.
7. Run available tests and fix regressions.
8. Provide setup instructions, required environment variables, deployment steps, and a list of hardware tests still needed.

Work directly in the existing project files. Do not stop after producing a design mockup or a written proposal. Implement as much as the available environment and connected services permit, and clearly identify anything that requires my credentials, approval, or physical hardware.

Final Deliverables

Provide:

- A working integrated EV charging UI featuring the car-and-charger visual.
- A functional backend AI Copilot using real, validated tools.
- A Digital Twin simulation feature.
- Explainable diagnostic recommendations.
- Safe and authenticated command handling.
- Tests, setup instructions, and a concise implementation report.
- A list of limitations and remaining hardware-validation steps.

Prioritize real functionality, visual quality, safety, and maintainability over adding unnecessary AI complexity.