"""Render normalized outcomes as JUnit XML without copying raw Forge output."""

from xml.etree import ElementTree as ET

from .summary import describe_result


def _issue(case, kind, message, *, error=False):
    node = ET.SubElement(case, "error" if error else "failure", type=kind, message=message)
    node.text = message


def _property(suite, row, label):
    case = ET.SubElement(suite, "testcase", classname=suite.get("name"), name=row["id"])
    cell = row["outcomes"][label] if "outcomes" in row else row
    if not cell or not cell["status"]:
        _issue(case, "missing_property", "Missing property")
        return

    status = cell["status"]
    detail = describe_result(cell)
    if status != "pass":
        _issue(case, status, f"{status} ({detail})", error=status == "error")
    elif row["status"] == "binding_changed":
        _issue(case, "binding_changed", "Different test bindings across runs")
    elif cell.get("regressions"):
        _issue(case, "regression", detail)
    elif cell.get("policy_violations"):
        _issue(case, "below_policy", detail)
    if cell["metrics"]:
        lines = [" ".join(f"{key}={value}" for key, value in cell["metrics"].items())]
        for name, sample in cell.get("transitions", {}).items():
            fields = ("gate", "attempts", "changed", "denied", "no_op", "skipped", "minimum_per_sequence")
            lines.append(name + " " + " ".join(f"{key}={sample[key]}" for key in fields))
        ET.SubElement(case, "system-out").text = "\n".join(lines)


def _totals(element):
    for attribute, tag in (("tests", "testcase"), ("failures", "failure"), ("errors", "error")):
        element.set(attribute, str(sum(1 for _ in element.iter(tag))))
    element.set("skipped", "0")


def render_junit(result):
    root = ET.Element("testsuites", name="InvariantKit")
    forge = result.get("forge", {})
    labels = result.get("runs") or sorted(forge) or [None]
    for label in labels:
        name = f"InvariantKit.{label}" if label is not None else "InvariantKit"
        suite = ET.SubElement(root, "testsuite", name=name)
        if "provenance" in result:
            provenance = result["provenance"]
            if "runs" in result:
                provenance = provenance.get(label, {})
            properties = ET.SubElement(suite, "properties")
            ET.SubElement(properties, "property", name="seed", value=provenance.get("seed") or "unknown")
        for row in result["results"]:
            _property(suite, row, label)
        if label in forge:
            # Account separately for the Forge exit status, including failures outside the catalog.
            run = forge[label]
            case = ET.SubElement(suite, "testcase", classname=name, name="forge")
            if run["exit_code"] or run["failed_tests"]:
                message = f"Forge exit code {run['exit_code']}, failed tests {run['failed_tests']}"
                _issue(case, "forge_suite", message)
        _totals(suite)
    _totals(root)
    ET.indent(root)
    return ET.tostring(root, encoding="utf-8", xml_declaration=True) + b"\n"
