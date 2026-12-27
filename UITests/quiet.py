"""Changes how the UI tests are run. Both things slow these small machines down until iOS hardly answers."""
import plistlib
import sys


def quiet(value):
    if isinstance(value, dict):
        # Every line that iOS notes down would also be sent to the test's output, which can't keep up.
        value.pop("OS_ACTIVITY_DT_MODE", None)
        value.pop("IDE_CHOSEN_LOGGING_METHOD", None)
        # Filming the largest iPhone takes more memory than there is.
        if "PreferredScreenCaptureFormat" in value:
            value["PreferredScreenCaptureFormat"] = "screenshots"
        value = value.values()
    if not isinstance(value, (str, bytes)) and hasattr(value, "__iter__"):
        for part in list(value):
            quiet(part)


for path in sys.argv[1:]:
    with open(path, "rb") as file:
        plan = plistlib.load(file)
    quiet(plan)
    with open(path, "wb") as file:
        plistlib.dump(plan, file)
