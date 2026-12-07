"""Check schemas/*.schema.json against JSON Schema draft 7, and the example
configs in config/ against their schema.

Usage: python3 tests/common/validate_schemas.py
"""
import json
import pathlib

import jsonschema

ROOT = pathlib.Path(__file__).resolve().parents[2]


def main():
    for os_name in ("windows", "ubuntu", "rhel"):
        schema = json.loads((ROOT / "schemas" / f"{os_name}.schema.json").read_text(encoding="utf-8"))
        jsonschema.Draft7Validator.check_schema(schema)
        example = json.loads((ROOT / "config" / f"{os_name}.example.json").read_text(encoding="utf-8"))
        jsonschema.Draft7Validator(schema).validate(example)
        # A typo in a key must be caught.
        example["computerNmae"] = "x"
        errors = list(jsonschema.Draft7Validator(schema).iter_errors(example))
        assert errors, f"{os_name}: an unknown key was not reported"
        print(f"{os_name}: schema and example config are valid")


if __name__ == "__main__":
    main()
