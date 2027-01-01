import json
import subprocess
import sys

from settings_file import merged_toml, read, replace

path, settings_path, herdr = sys.argv[1:]
with open(settings_path) as f:
    settings = json.load(f)
text = read(path)
try:
    new = merged_toml(text, settings)
except ValueError as error:
    sys.exit(f"herdr-settings: {path}: {error}")
if new != text:
    replace(path, new)
    reload = [herdr, "server", "reload-config"]
    subprocess.run(reload, capture_output=True, check=False)
