#!/usr/bin/env python3
import argparse
import ast
import io
import json
import re
import subprocess
import sys
import tarfile
from collections import defaultdict
from pathlib import Path


def load_sources(repo, rev, root):
    if rev:
        data = subprocess.run(
            ['git', '-C', repo, 'archive', '--format=tar', rev, '--', root],
            check=True, capture_output=True,
        ).stdout
        with tarfile.open(fileobj=io.BytesIO(data)) as tar:
            for member in tar.getmembers():
                if member.isfile() and member.name.endswith('.py'):
                    yield member.name, tar.extractfile(member).read().decode('utf-8', 'replace')
        return
    for path in sorted((Path(repo) / root).rglob('*.py')):
        yield str(path.relative_to(repo)), path.read_text('utf-8', 'replace')


def base_name(node):
    if isinstance(node, ast.Name):
        return node.id
    if isinstance(node, ast.Attribute):
        return node.attr
    if isinstance(node, ast.Subscript):
        return base_name(node.value)
    return None


class ClassInfo:
    def __init__(self, name, path, line, bases):
        self.name = name
        self.path = path
        self.line = line
        self.bases = bases
        self.methods = {}
        self.registrations = []

    @property
    def key(self):
        return f'{self.path}::{self.name}'


def calls_super(func, method_name):
    for node in ast.walk(func):
        if isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute) and node.func.attr == method_name:
            target = node.func.value
            if isinstance(target, ast.Call) and isinstance(target.func, ast.Name) and target.func.id == 'super':
                return True
            if isinstance(target, ast.Name):
                return True
    return False


class Index:
    def __init__(self):
        self.classes = []
        self.by_name = defaultdict(list)
        self.functions = defaultdict(list)
        self.references = defaultdict(list)
        self._mro_cache = {}

    def add_module(self, path, source):
        try:
            tree = ast.parse(source)
        except SyntaxError as ex:
            print(f'warning: {path}: {ex}', file=sys.stderr)
            return
        for node in tree.body:
            if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
                self.functions[node.name].append((path, node.lineno, None))
        self._walk(path, tree, None, None)

    def _walk(self, path, node, cls, func):
        for child in ast.iter_child_nodes(node):
            if isinstance(child, ast.ClassDef):
                info = ClassInfo(child.name, path, child.lineno, [b for b in map(base_name, child.bases) if b])
                self.classes.append(info)
                self.by_name[child.name].append(info)
                for item in child.body:
                    if isinstance(item, (ast.FunctionDef, ast.AsyncFunctionDef)):
                        info.methods[item.name] = item
                self._walk(path, child, info, None)
                continue
            if isinstance(child, (ast.FunctionDef, ast.AsyncFunctionDef)):
                self._walk(path, child, cls, child)
                continue
            self._record(path, child, cls, func)
            self._walk(path, child, cls, func)

    def _record(self, path, node, cls, func):
        where = (path, getattr(node, 'lineno', 0), cls.name if cls else None, func.name if func else None)
        if isinstance(node, ast.Attribute):
            self.references[node.attr].append(where)
        elif isinstance(node, ast.Name):
            self.references[node.id].append(where)
        if (
            cls is not None
            and isinstance(node, ast.Call)
            and isinstance(node.func, ast.Attribute)
            and node.func.attr in ('append', 'extend', 'insert')
            and isinstance(node.func.value, ast.Attribute)
        ):
            registry = node.func.value.attr
            args = node.args[1:] if node.func.attr == 'insert' else node.args
            for arg in args:
                values = arg.elts if isinstance(arg, (ast.List, ast.Tuple)) else [arg]
                for value in values:
                    name = base_name(value)
                    if name:
                        cls.registrations.append((registry, name, node.lineno, func.name if func else None))

    def resolve(self, name, near_path):
        found = self.by_name.get(name, [])
        if len(found) > 1:
            same_file = [c for c in found if c.path == near_path]
            if len(same_file) == 1:
                return same_file
        return found

    def mro(self, cls, seen=None):
        if seen is None and cls.key in self._mro_cache:
            return self._mro_cache[cls.key]
        result = self._mro(cls, seen or set())
        if seen is None:
            self._mro_cache[cls.key] = result
        return result

    def _mro(self, cls, seen):
        if cls.key in seen:
            return [cls]
        seen = seen | {cls.key}
        sequences = []
        for base in cls.bases:
            for resolved in self.resolve(base, cls.path)[:1]:
                sequences.append(self._mro(resolved, seen))
        sequences.append([self.resolve(b, cls.path)[0] for b in cls.bases if self.resolve(b, cls.path)])
        result = [cls]
        sequences = [list(s) for s in sequences if s]
        while sequences:
            for seq in sequences:
                head = seq[0]
                if not any(head in s[1:] for s in sequences):
                    break
            else:
                head = sequences[0][0]
            result.append(head)
            sequences = [[c for c in s if c is not head] for s in sequences]
            sequences = [s for s in sequences if s]
        return result

    def subclasses(self, root):
        children = defaultdict(list)
        for cls in self.classes:
            for base in cls.bases:
                for resolved in self.resolve(base, cls.path):
                    children[resolved.key].append(cls)
        out, stack, seen = [], [root], set()
        while stack:
            cls = stack.pop()
            if cls.key in seen:
                continue
            seen.add(cls.key)
            out.append(cls)
            stack.extend(children[cls.key])
        return out


def build_items(index, base, symbols, registries, prefix=''):
    roots = index.by_name.get(base, [])
    if not roots:
        sys.exit(f'error: base class {base} not found')
    family = []
    for root in roots:
        family.extend(c for c in index.subclasses(root) if c not in family)
    family.sort(key=lambda c: (c.path, c.line))
    items = []

    def add(kind, text, detail):
        number = sum(1 for i in items if i['kind'] == kind) + 1
        items.append({'id': f'{prefix}{kind}{number}', 'kind': kind, 'text': text, 'detail': detail})

    for symbol in symbols:
        users = defaultdict(list)
        for cls in family:
            owner = next((c for c in index.mro(cls) if symbol in c.methods), None)
            users[owner.key if owner else '-'].append(cls.name)
        for cls in index.classes:
            if symbol in cls.methods:
                line = cls.methods[symbol].lineno
                used = users.get(cls.key, [])
                add('D', f'`{symbol}` defined in `{cls.name}` ({cls.path}:{line})',
                    f'resolved for {len(used)} class(es) of {base}: {", ".join(used) or "none"}')
        for path, line, _ in index.functions.get(symbol, []):
            add('D', f'`{symbol}` module-level function ({path}:{line})', '')
        for path, line, cls_name, func in sorted(set(index.references.get(symbol, []))):
            add('C', f'`{symbol}` referenced at {path}:{line}', f'in {cls_name or "<module>"}.{func or "<body>"}')

    if 'auto' in registries:
        known = set(index.functions) | {m for c in index.classes for m in c.methods}
        found = {reg for c in family for reg, name, _, _ in c.registrations if name in known}
        registries = sorted((set(registries) - {'auto'}) | found)
    for registry in registries:
        hooks = {}
        for cls in family:
            reached = True
            for ancestor in index.mro(cls):
                for reg, name, line, func in ancestor.registrations:
                    if reg != registry:
                        continue
                    resolved = next((c for c in index.mro(cls) if func in c.methods), None)
                    if func == '__init__':
                        if not reached:
                            continue
                    elif resolved is not ancestor:
                        continue
                    hook = hooks.setdefault(name, {'registered': set(), 'classes': []})
                    hook['registered'].add(f'{ancestor.name}.{func} ({ancestor.path}:{line})')
                    if cls.name not in hook['classes']:
                        hook['classes'].append(cls.name)
                init = ancestor.methods.get('__init__')
                if init is not None and not calls_super(init, '__init__'):
                    reached = False
        for name, hook in sorted(hooks.items()):
            defs = [f'{p}:{l}' for p, l, _ in index.functions.get(name, [])]
            defs += [f'{c.path}:{c.methods[name].lineno}' for c in index.classes if name in c.methods]
            detail = f'registered by {", ".join(sorted(hook["registered"]))}; active in {len(hook["classes"])} class(es): {", ".join(hook["classes"])}'
            add('H', f'hook `{name}` in `{registry}` (defined {", ".join(defs) or "not found"})', detail)
    return items


def cmd_list(args):
    if args.prefix and not re.fullmatch(r'[A-Z]+', args.prefix):
        sys.exit('error: --prefix takes uppercase letters only')
    index = Index()
    for path, source in load_sources(args.repo, args.rev, args.root):
        index.add_module(path, source)
    items = build_items(index, args.base, args.symbol, args.registry, args.prefix)
    if args.json:
        Path(args.json).write_text(json.dumps(items, ensure_ascii=False, indent=1))
    print(f'# Inventory: base `{args.base}`, rev {args.rev or "working tree"}, {len(items)} items')
    print('Every item below needs its own verdict line in the report: `[ID] ok — <why, file:line>`, '
          '`[ID] finding <N>` or `[ID] unverified — <why>`. One line per item; ranges and groups do not count.')
    for item in items:
        print(f'- [{item["id"]}] {item["text"]}' + (f' — {item["detail"]}' if item['detail'] else ''))


VERDICT_LINE = re.compile(r'^\s*(?:[-*]\s*)?\[([A-Z]+\d+)\]\s*[:\-—–]?\s*(ok|finding|unverified)\b', re.IGNORECASE)


def cmd_check(args):
    items = [item for path in args.items for item in json.loads(Path(path).read_text())]
    ids = [item['id'] for item in items]
    duplicates = sorted({i for i in ids if ids.count(i) > 1})
    if duplicates:
        sys.exit(f'error: the same id in several item files: {", ".join(duplicates)}; give each list run its own --prefix')
    cited = set()
    for line in Path(args.report).read_text().splitlines():
        match = VERDICT_LINE.match(line)
        if match:
            cited.add(match.group(1))
    missing = [i for i in items if i['id'] not in cited]
    for item in missing:
        print(f'MISSING [{item["id"]}] {item["text"]}')
    for unknown in sorted(cited - set(ids)):
        print(f'UNKNOWN [{unknown}] has a verdict but is not in the inventory')
    print(f'{len(items) - len(missing)}/{len(items)} items have a verdict')
    sys.exit(1 if missing else 0)


def main():
    parser = argparse.ArgumentParser(description='List every definition, reference and registered hook a change must cover, then check a report covers each.')
    sub = parser.add_subparsers(dest='cmd', required=True)
    lst = sub.add_parser('list')
    lst.add_argument('--repo', default='.')
    lst.add_argument('--rev', help='git revision to read; default: working tree')
    lst.add_argument('--root', required=True, help='package directory inside the repo')
    lst.add_argument('--base', required=True, help='class whose subclasses form the family')
    lst.add_argument('--symbol', action='append', default=[], help='method or function the change touches')
    lst.add_argument('--registry', action='append', default=[], help='attribute that collects callbacks via append/extend/insert; "auto" adds every such attribute of the family whose entries are known functions')
    lst.add_argument('--json', help='write items to this file for the check command')
    lst.add_argument('--prefix', default='', help='uppercase letters put before every id, to keep ids of several runs apart')
    lst.set_defaults(func=cmd_list)
    chk = sub.add_parser('check')
    chk.add_argument('--items', required=True, action='append', help='items file of a list run; repeat for several runs')
    chk.add_argument('--report', required=True)
    chk.set_defaults(func=cmd_check)
    args = parser.parse_args()
    args.func(args)


if __name__ == '__main__':
    main()
