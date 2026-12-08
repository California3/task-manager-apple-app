"""Select a supported test destination from simctl's runtime inventory."""
import json
import sys

runtimes = {
    "iPhone 17": (27, 0),
    "iPhone Duo": (27, 1),
    "iPad Pro 11-inch (M5)": (27, 0),
}
model = sys.argv[1]
matches = []
for runtime in json.load(sys.stdin)["runtimes"]:
    if not runtime.get("isAvailable") or not runtime["identifier"].startswith("com.apple.CoreSimulator.SimRuntime.iOS-"):
        continue
    version = tuple(map(int, runtime["version"].split(".")))
    if version[:2] == runtimes[model]:
        for device in runtime.get("supportedDeviceTypes", []):
            if device["name"] == model:
                matches.append((version, runtime["identifier"], device["identifier"]))
if not matches:
    sys.exit("Install a compatible simulator runtime for " + model + " in Xcode.")
_, runtime_id, device_id = max(matches)
print(device_id, runtime_id)
