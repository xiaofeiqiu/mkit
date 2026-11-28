#!/usr/bin/env python3
"""Check that service accesses in addons/mkit match the module declarations.

Module declarations are read from the MkitModule.define(...) calls in
kernel/bootstrap/kernel_modules.gd and modules/mkit_modules.gd. A module owns the
directories that contain its service classes (and their subdirectories); every file
there counts as that module's code. A service class file belongs to its own module
only. Any other file in a directory holding service classes of several modules is
owned by all of them and must be valid for each owner; the most specific owned
directory wins.

Service accesses: Mkit.<accessor>(), ServiceRegistry.get_port/has_service(X.SERVICE_ID),
ServiceRegistry.get_port/has_service("literal"), and get_port/has_service(SERVICE_ID)
inside a class that declares SERVICE_ID. An access is "guarded" by a positive if/elif condition or a negative early-return guard.
This is a lexical check, not a complete control-flow analysis. Rules:

- unguarded access: target is core, the owning module itself, or one of its requires;
  in files owned by no module, only core.
- guarded access: in an owned file the target must be the owning module itself or in
  its optional list; a guard on a required module is a silent fallback and is
  reported. Guards on core are not checked. Files owned by no module may guard any
  module.
- _on_services_ready() / _on_services_shutdown() must not access optional modules.
- dynamic service ids and node-path lookups of services are reported.
- ids not provided by any module (scene self-registered services such as ui, debug)
  are skipped.

kernel/bootstrap/, ServiceRegistry and the Mkit facade are not checked. This is a
regex-level check: declarations that cannot be parsed are reported, never skipped.
"""

from __future__ import annotations

import re
import sys
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ADDON = ROOT / "addons" / "mkit"
DECLARATION_FILES = (
    ADDON / "kernel" / "bootstrap" / "kernel_modules.gd",
    ADDON / "modules" / "mkit_modules.gd",
)
FACADE = ADDON / "modules" / "mkit.gd"
EXCLUDED = (
    ADDON / "kernel" / "bootstrap",
    ADDON / "kernel" / "services" / "service_registry.gd",
    FACADE,
)
CORE = "core"
CORE_ID_EXPR = "ModuleCatalog.CORE_ID"
HOOKS = ("_on_services_ready", "_on_services_shutdown", "_on_services_stopping", "_services_shutdown_blocker")

CLASS_NAME_RE = re.compile(r"^class_name\s+(\w+)", re.M)
SERVICE_ID_RE = re.compile(r'^const\s+SERVICE_ID\s*:?\s*\w*\s*:?=\s*"([^"]+)"', re.M)
FUNC_RE = re.compile(r"^\s*(?:static\s+)?func\s+(\w+)")
CLASS_RE = re.compile(r"^\s*class\s+\w+")
FACADE_RE = re.compile(r"static func (\w+)\(\) -> \w+:\n\treturn _composed\(\"\w+\", (\w+)\.SERVICE_ID")
MKIT_CALL_RE = re.compile(r"\bMkit\.(\w+)\(\)")
REGISTRY_CALL_RE = re.compile(r"\bServiceRegistry\.(get_port|has_service)\(\s*([^)]*?)\s*\)")
NODE_PATH_RE = re.compile(r"ServiceRegistry\.(get_node|get_node_or_null|find_child|find_children)\(|/root/ServiceRegistry")


@dataclass
class Module:
    module_id: str
    requires: list[str]
    optional: list[str]
    service_classes: list[str]
    source: str
    directories: list[Path] = field(default_factory=list)


@dataclass(frozen=True)
class Access:
    service_id: str
    guarded: bool
    function: str
    line: int
    text: str


def strip_comment(line: str) -> str:
    in_string: str | None = None
    for index, char in enumerate(line):
        if in_string:
            if char == in_string and line[index - 1] != "\\":
                in_string = None
        elif char in "\"'":
            in_string = char
        elif char == "#":
            return line[:index]
    return line


def split_top_level(text: str) -> list[str]:
    parts, depth, current, in_string = [], 0, [], None
    for char in text:
        if in_string:
            current.append(char)
            if char == in_string:
                in_string = None
            continue
        if char in "\"'":
            in_string = char
        elif char in "([{":
            depth += 1
        elif char in ")]}":
            depth -= 1
        elif char == "," and depth == 0:
            parts.append("".join(current).strip())
            current = []
            continue
        current.append(char)
    if "".join(current).strip():
        parts.append("".join(current).strip())
    return parts


def balanced_call_args(text: str, open_index: int) -> str | None:
    depth = 0
    for index in range(open_index, len(text)):
        if text[index] == "(":
            depth += 1
        elif text[index] == ")":
            depth -= 1
            if depth == 0:
                return text[open_index + 1 : index]
    return None


def parse_string_list(expr: str) -> list[str] | None:
    expr = expr.strip()
    if not (expr.startswith("[") and expr.endswith("]")):
        return None
    items = split_top_level(expr[1:-1])
    values = []
    for item in items:
        match = re.fullmatch(r'"([^"]*)"', item)
        if match is None:
            return None
        values.append(match.group(1))
    return values


def parse_declarations(errors: list[str]) -> dict[str, Module]:
    modules: dict[str, Module] = {}
    for path in DECLARATION_FILES:
        text = "\n".join(strip_comment(line) for line in path.read_text().splitlines())
        for match in re.finditer(r"MkitModule\.define\(", text):
            where = f"{path.relative_to(ROOT)}:{text.count(chr(10), 0, match.start()) + 1}"
            args_text = balanced_call_args(text, match.end() - 1)
            args = split_top_level(args_text) if args_text is not None else []
            if not 1 <= len(args) <= 4:
                errors.append(f"{where}: cannot parse MkitModule.define(...)")
                continue
            id_match = re.fullmatch(r'"([^"]+)"', args[0])
            module_id = CORE if args[0] == CORE_ID_EXPR else (id_match.group(1) if id_match else None)
            requires = parse_string_list(args[1]) if len(args) > 1 else []
            optional = parse_string_list(args[3]) if len(args) > 3 else []
            services = []
            if len(args) > 2:
                body = args[2].strip()
                if not (body.startswith("{") and body.endswith("}")):
                    services = None
                else:
                    for entry in split_top_level(body[1:-1]):
                        pair = re.fullmatch(r"(\w+)\.SERVICE_ID\s*:\s*(\w+)", entry)
                        if pair is None or pair.group(1) != pair.group(2):
                            services = None
                            break
                        services.append(pair.group(1))
            if module_id is None or requires is None or optional is None or services is None:
                errors.append(f"{where}: MkitModule.define(...) must use the fixed format (string id, string lists, {{Class.SERVICE_ID: Class}})")
                continue
            if module_id in modules:
                errors.append(f"{where}: duplicate module '{module_id}'")
                continue
            modules[module_id] = Module(module_id, requires, optional, services, where)
    return modules


def index_classes() -> tuple[dict[str, Path], dict[str, str]]:
    class_files: dict[str, Path] = {}
    class_service_ids: dict[str, str] = {}
    for path in ADDON.rglob("*.gd"):
        text = path.read_text()
        name = CLASS_NAME_RE.search(text)
        if name is None:
            continue
        class_files[name.group(1)] = path
        service_id = SERVICE_ID_RE.search(text)
        if service_id is not None:
            class_service_ids[name.group(1)] = service_id.group(1)
    return class_files, class_service_ids


def is_within(path: Path, directory: Path) -> bool:
    return path == directory or directory in path.parents


def is_excluded(path: Path) -> bool:
    return any(is_within(path, excluded) for excluded in EXCLUDED)


def resolve_id_expr(expr: str, class_service_ids: dict[str, str], own_class: str | None) -> str | None:
    literal = re.fullmatch(r'"([^"]+)"', expr)
    if literal:
        return literal.group(1)
    constant = re.fullmatch(r"(\w+)\.SERVICE_ID", expr)
    if constant:
        return class_service_ids.get(constant.group(1))
    if expr == "SERVICE_ID" and own_class is not None:
        return class_service_ids.get(own_class)
    return None


def scan_file(
    path: Path,
    facade: dict[str, str],
    class_service_ids: dict[str, str],
    errors: list[str],
) -> list[Access]:
    rel = path.relative_to(ROOT)
    raw_lines = path.read_text().splitlines()
    text_lines = [strip_comment(line) for line in raw_lines]
    own_name = CLASS_NAME_RE.search(path.read_text())
    own_class = own_name.group(1) if own_name else None
    accesses: list[Access] = []
    function = ""
    # Guard intervals refer to source line numbers. A negative check guards
    # only code after its returning branch, never the missing-service branch.
    guards: list[tuple[str, int, int]] = []
    for number, line in enumerate(text_lines, start=1):
        if not line.strip():
            continue
        indent = len(line) - len(line.lstrip())
        guards = [(sid, start, end) for sid, start, end in guards if end > number]
        same_line_guards: set[str] = set()
        func = FUNC_RE.match(line)
        if func or CLASS_RE.match(line):
            function = func.group(1) if func else ""
            guards = []
        if NODE_PATH_RE.search(line):
            errors.append(f"{rel}:{number}: services must be looked up through Mkit or ServiceRegistry.get_port(), not node paths")
        events: list[tuple[int, str, str | None]] = []
        for match in REGISTRY_CALL_RE.finditer(line):
            service_id = resolve_id_expr(match.group(2), class_service_ids, own_class)
            if service_id is None:
                errors.append(f"{rel}:{number}: dynamic service id '{match.group(2)}' cannot be checked")
                continue
            events.append((match.start(), match.group(1), service_id))
        for match in MKIT_CALL_RE.finditer(line):
            if match.group(1) == "ui":
                continue
            service_id = facade.get(match.group(1))
            if service_id is None:
                errors.append(f"{rel}:{number}: unknown Mkit accessor {match.group(1)}()")
                continue
            events.append((match.start(), "access", service_id))
        for position, kind, service_id in sorted(events, key=lambda item: item[0]):
            if kind == "has_service":
                condition = line.strip()
                if not re.match(r"(?:if|elif)\s+", condition) or re.search(r"\bor\b", condition):
                    continue
                match = REGISTRY_CALL_RE.match(line, position)
                if not match:
                    continue
                prefix = line[:position].strip()
                suffix = line[match.end():].strip()
                # The first nonblank line at the same or lower indentation
                # terminates this branch. The first lower one ends its scope.
                branch_end = scope_end = len(text_lines) + 1
                body = []
                for index, following in enumerate(text_lines[number:], start=number + 1):
                    if not following.strip():
                        continue
                    depth = len(following) - len(following.lstrip())
                    if depth <= indent and branch_end == len(text_lines) + 1:
                        branch_end = index
                    if depth < indent:
                        scope_end = index
                        break
                    if depth > indent and branch_end == len(text_lines) + 1:
                        body.append((depth, following.strip()))
                if prefix == "if not" and suffix == ":":
                    if body and any(depth == body[0][0] and re.match(r"return\b", statement)
                                    for depth, statement in body):
                        guards.append((service_id, branch_end, scope_end))
                elif ((prefix in ("if", "elif") or re.search(r"\band$", prefix))
                      and prefix.count("(") == prefix.count(")")
                      and (suffix == ":" or re.match(r"and\b", suffix))):
                    same_line_guards.add(service_id)
                    guards.append((service_id, number + 1, branch_end))
            else:
                active = service_id in same_line_guards or any(
                    sid == service_id and start <= number < end for sid, start, end in guards)
                accesses.append(Access(service_id, active, function, number, raw_lines[number - 1].strip()))
    return accesses


def main() -> int:
    errors: list[str] = []
    modules = parse_declarations(errors)
    class_files, class_service_ids = index_classes()
    facade = {name: class_service_ids.get(cls, "") for name, cls in FACADE_RE.findall(FACADE.read_text())}
    if len(facade) < 20:
        errors.append(f"{FACADE.relative_to(ROOT)}: could not parse the facade accessors")

    service_module: dict[str, str] = {}
    for module in modules.values():
        for service_class in module.service_classes:
            path = class_files.get(service_class)
            service_id = class_service_ids.get(service_class)
            if path is None or service_id is None:
                errors.append(f"{module.source}: service class {service_class} not found or has no SERVICE_ID")
                continue
            service_module[service_id] = module.module_id
            if path.parent not in module.directories:
                module.directories.append(path.parent)
        for dependency in module.requires + module.optional:
            if dependency not in modules:
                errors.append(f"{module.source}: module '{module.module_id}' references unknown module '{dependency}'")

    for path in sorted(ADDON.rglob("*.gd")):
        if is_excluded(path):
            continue
        owners = [m for m in modules.values() if any(class_files.get(c) == path for c in m.service_classes)]
        if not owners:
            owners = [m for m in modules.values() if any(is_within(path, d) for d in m.directories)]
        # The most specific directory wins.
        if owners:
            depth = max(len(d.parts) for m in owners for d in m.directories if is_within(path, d))
            owners = [m for m in owners if any(is_within(path, d) and len(d.parts) == depth for d in m.directories)]
        rel = path.relative_to(ROOT)
        for access in scan_file(path, facade, class_service_ids, errors):
            target = service_module.get(access.service_id)
            if target is None:
                continue
            where = f"{rel}:{access.line}"
            in_hook = access.function in HOOKS
            if target == CORE:
                continue
            if not owners:
                if not access.guarded:
                    errors.append(f"{where}: unguarded access to '{target}' from code owned by no module; guard it with has_service() ({access.text})")
                continue
            for owner in owners:
                if in_hook and target in owner.optional:
                    errors.append(f"{where}: {access.function}() of module '{owner.module_id}' must not use optional module '{target}' ({access.text})")
                elif access.guarded:
                    if target in owner.requires:
                        errors.append(f"{where}: '{target}' is required by module '{owner.module_id}'; access it directly without a has_service() fallback ({access.text})")
                    elif target != owner.module_id and target not in owner.optional:
                        errors.append(f"{where}: module '{owner.module_id}' uses '{target}' optionally but does not list it in optional ({access.text})")
                elif target != owner.module_id and target not in owner.requires:
                    errors.append(f"{where}: module '{owner.module_id}' uses '{target}' without declaring it in requires ({access.text})")

    if errors:
        print("Module dependency violations:")
        for error in errors:
            print(f"  {error}")
        return 1
    print(f"Module dependencies match declarations ({len(modules)} modules).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
