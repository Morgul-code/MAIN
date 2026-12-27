import Foundation

/// Fixed build and test driver. No user bytes in argv, import search path or
/// environment. The only input is the checked readback of the private copy.
enum EngineeringPython {
    static let framework = "/Library/Developer/CommandLineTools/Library/Frameworks/Python3.framework"
    static let python = framework + "/Versions/3.9/bin/python3.9"
    static let sandbox = "/usr/bin/sandbox-exec"
    static let policy = """
    (version 1)
    (deny default)
    (import "dyld-support.sb")
    (allow process-exec (literal (param "PY")) (literal (param "LAUNCHER")))
    (allow file-read* file-map-executable file-test-existence
        (subpath (param "FRAMEWORK")) (subpath "/usr/lib") (subpath "/System/Library")
        (literal "/dev/null") (literal "/dev/urandom"))
    (allow sysctl-read)
    (allow file-read-metadata file-test-existence (path-ancestors (param "PY")) (literal (param "CWD")))
    """

    static func arguments(_ command: EngineeringCommand, cwd: String) -> [String] {
        ["-D", "PY=" + python, "-D", "FRAMEWORK=" + framework,
         "-D", "LAUNCHER=" + framework + "/Versions/3.9/Resources/Python.app/Contents/MacOS/Python",
         "-D", "CWD=" + cwd, "-p", policy, python, "-I", "-B", "-S", "-c", driver, command.rawValue]
    }

    // Only numeric, side-effect-free module functions and explicit equality
    // tests. Validate the entire AST before executing even a single definition.
    // Compile assertions separately so one failure cannot hide later cases.
    static let driver = #"""
    import ast as a, sys, json, resource, unittest, os
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    resource.setrlimit(resource.RLIMIT_CPU, (12, 12))
    resource.setrlimit(resource.RLIMIT_FSIZE, (0, 0))
    resource.setrlimit(resource.RLIMIT_NOFILE, (24, 24))
    sys.setrecursionlimit(160)
    def finish(code, kind, cases=None, line=0):
        print(json.dumps(dict(kind=kind, path=path, line=line, cases=cases or []), separators=(',',':')))
        if code:
            print(kind, file=sys.stderr)
        sys.exit(code)

    path = ''
    # Refuse to consume project input if data reads outside the runtime work.
    try:
        os.listdir('.')
    except PermissionError:
        pass
    else:
        finish(4, 'isolation')
    payload = json.load(sys.stdin)
    files, tests = payload['files'], set(payload['tests'])
    modules, bodies, links, suites = {}, {}, {}, []
    class Unsupported(Exception): pass
    def require(ok):
        if not ok: raise Unsupported()
    def numeric(n):
        require(isinstance(n, (a.Constant,a.UnaryOp)))
        v = a.literal_eval(n)
        require(type(v) in (bool,int) and abs(v) <= 1000000)
        return v
    def identifier(s):
        return s.isascii() and s.isidentifier() and not s.startswith('__')
    def signature(n):
        args = n.args
        require(identifier(n.name) and not n.decorator_list and not n.returns)
        require(not (args.defaults or args.kwonlyargs or args.posonlyargs or args.vararg or args.kwarg))
        require(all(identifier(x.arg) and not x.annotation for x in args.args))
        return [x.arg for x in args.args]
    def source(n):
        require(len(signature(n)) <= 6)
        allowed = (a.Return,a.If,a.While,a.Pass,a.Assign,a.BinOp,a.UnaryOp,a.Name,a.Load,a.Store,
                   a.IfExp,a.Compare,a.BoolOp,a.And,a.Or,a.Not,a.Eq,a.NotEq,a.Lt,a.LtE,a.Gt,a.GtE,
                   a.Add,a.Sub,a.Mult,a.FloorDiv,a.Div,a.Mod,a.USub,a.UAdd,a.Constant,a.Call)
        for stmt in n.body:
            for x in a.walk(stmt):
                require(isinstance(x, allowed))
                if isinstance(x,a.Name): require(identifier(x.id))
                if isinstance(x,a.Constant): numeric(x)
                if isinstance(x,a.Call): require(isinstance(x.func,a.Name) and not x.keywords)
                if isinstance(x,a.Assign): require(len(x.targets)==1 and isinstance(x.targets[0],a.Name))
    def assertion(n, method=False):
        if isinstance(n,a.Assert):
            e = n.test
            require(n.msg is None and isinstance(e,a.Compare) and len(e.ops)==1 and isinstance(e.ops[0],a.Eq))
            call, right = e.left, e.comparators[0]
        else:
            require(method and isinstance(n,a.Expr) and isinstance(n.value,a.Call))
            f = n.value.func
            require(isinstance(f,a.Attribute) and f.attr=='assertEqual' and isinstance(f.value,a.Name)
                    and f.value.id=='self' and len(n.value.args)==2 and not n.value.keywords)
            call, right = n.value.args
        require(isinstance(call,a.Call) and isinstance(call.func,a.Name) and not call.keywords)
        name = call.func.id
        require(name in links[path] and len(call.args)<=6)
        inputs = [numeric(v) for v in call.args]
        expected = numeric(right)
        require(len(suites)<96)
        suites.append((path,n.lineno,name,inputs,expected,compile(a.Module(body=[n],type_ignores=[]),path,'exec')))
    def testfn(n, method=False):
        require(isinstance(n,a.FunctionDef) and n.name.startswith('test'))
        require(signature(n)==(['self'] if method else []))
        for stmt in n.body: assertion(stmt,method)
    try:
        for path, text in sorted(files.items()):
            # Compile the exact original bytes as UTF-8 text, including tests.
            compile(text,path,'exec')
            tree = a.parse(text,path)
            require(sum(1 for _ in a.walk(tree))<=3000)
            module = path[:-3].replace('/','.')
            require(module not in modules and all(identifier(s) for s in module.split('.')))
            modules[module] = path
            bodies[path], links[path] = {}, {}
            start = len(suites)
            for n in tree.body:
                if isinstance(n,a.ImportFrom):
                    require(not n.level and n.module)
                    for item in n.names:
                        require(identifier(item.name) and not item.asname and item.name not in links[path])
                        links[path][item.name] = n.module
                elif path not in tests:
                    require(isinstance(n,a.FunctionDef) and n.name not in bodies[path])
                    source(n)
                    bodies[path][n.name] = n
                elif isinstance(n,a.Import):
                    require(len(n.names)==1 and n.names[0].name=='unittest' and not n.names[0].asname)
                elif isinstance(n,a.ClassDef):
                    require(not n.decorator_list and not n.keywords and len(n.bases)==1)
                    base = n.bases[0]
                    require(isinstance(base,a.Attribute) and base.attr=='TestCase'
                            and isinstance(base.value,a.Name) and base.value.id=='unittest')
                    for method in n.body: testfn(method,True)
                elif isinstance(n,a.FunctionDef): testfn(n)
                else: assertion(n)
            if path in tests: require(len(suites)>start)
        for path in files:
            for name, module in links[path].items():
                require(module in modules and name in bodies[modules[module]] and name not in bodies[path])
            known = set(bodies[path]) | set(links[path]) | {'abs','min','max'}
            for fn in bodies[path].values():
                for x in a.walk(fn):
                    if isinstance(x,a.Call): require(x.func.id in known)
        require(suites)
    except SyntaxError as exc:
        finish(2, 'syntax', line=exc.lineno or 0)
    except (Unsupported,ValueError,TypeError,RecursionError):
        finish(3, 'unsupported')
    path = ''
    if sys.argv[1]=='build':
        finish(0,'compiled')
    # Cap arithmetic growth even inside loops. Transform multiplication
    # only to enforce a size check; preserve Python operand order and result.
    def product(x,y):
        if abs(x)>2**128 or abs(y)>2**128: raise OverflowError()
        return x*y
    class Guard(a.NodeTransformer):
        def visit_BinOp(self,n):
            self.generic_visit(n)
            if not isinstance(n.op,a.Mult): return n
            return a.copy_location(a.Call(a.Name('__product',a.Load()),[n.left,n.right],[]),n)
    scopes = {}
    for file, defs in bodies.items():
        scope = scopes[file] = {'__builtins__':{},'min':min,'max':max,'abs':abs,'__product':product}
        for fn in defs.values():
            unit = a.Module(body=[fn],type_ignores=[])
            exec(compile(a.fix_missing_locations(Guard().visit(unit)),file,'exec'),scope)
    for file, imports in links.items():
        for name, module in imports.items():
            scopes[file][name] = scopes[modules[module]][name]
    results = []
    for test,line,name,args,expected,code in suites:
        dest = modules[links[test][name]]
        observed = []
        def record(*values):
            out = scopes[dest][name](*values)
            observed.append(out)
            return out
        try:
            exec(code,{'__builtins__':{},'self':unittest.TestCase(),name:record})
            passed = True
        except Exception:
            passed = False
        actual = observed[0] if observed else None
        shown = str(actual) if type(actual) in (int,float,bool) and abs(actual)<10**20 else 'error'
        results.append(dict(test=test,line=line,target=dest,symbol=name,inputs=[str(i) for i in args],
                            expected=str(expected),actual=shown,passed=passed))
    finish(0 if all(x['passed'] for x in results) else 1,'tested',results)
    """#
}
