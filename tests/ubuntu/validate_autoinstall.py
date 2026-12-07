"""Validate a generated autoinstall.yaml against Subiquity's JSON schema.

Usage: python3 validate_autoinstall.py <autoinstall-schema.json> <autoinstall.yaml>
"""
import json
import re
import sys

import jsonschema
import yaml


def main(schema_path, yaml_path):
    with open(schema_path, encoding="utf-8") as f:
        schema = json.load(f)
    with open(yaml_path, encoding="utf-8") as f:
        config = yaml.safe_load(f)

    jsonschema.validate(config, schema)

    # Things the schema does not check but the installer needs.
    assert config["version"] == 1, "version must be 1"
    for key in ("hostname", "username", "password"):
        assert config["identity"].get(key), f"identity.{key} is missing"
    assert re.fullmatch(r"\$6\$[./0-9A-Za-z]{1,16}\$[./0-9A-Za-z]{86}", config["identity"]["password"]), \
        "identity.password is not a SHA-512 crypt hash"
    print(f"{yaml_path} is valid autoinstall ({len(config.get('packages', []))} packages, "
          f"{len(config.get('snaps', []))} snaps)")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
