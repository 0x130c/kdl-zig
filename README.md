# kdl-zig

KDL v2 parser, mutable DOM, and formatter with strict KDL v1 fallback and
cross-version migration.

```zig
var doc = try kdl.parseFromSlice(gpa, source, .{}); // marker, v2, then v1
defer doc.deinit();

doc.version = .v2; // migrate when formatting
const output = try doc.formatAlloc(gpa, .{});
```

The CLI supports validation and formatting:

```sh
zig build run -- check config.kdl
zig build run -- fmt config.kdl
zig build run -- fmt --canonical config.kdl
zig build run -- fmt --to-v2 config.kdl
zig build run -- query 'dependencies > *' config.kdl
zig build run -- query --with-ancestors 'dependencies sqlite' config.kdl
zig build run -- query 'server:has(> route[method=POST])' config.kdl
```

Query selectors support node names, `*`, direct-child `>`, descendant
whitespace, property filters (`[key]` and `[key=value]`), unions with `,`, and
relative `:has(...)`. Inside `:has`, a leading `>` requires a direct child;
otherwise descendants are searched. Unions and nested `:has` expressions
inside `:has(...)` are not supported.

The CLI can also render a JSON node tree (`[{ "name", "args", "props",
"children" }]`) as canonical KDL, which is what the Nix settings format below
builds on:

```sh
echo '[{"name":"server","args":["web-01"],"props":{"port":8080}}]' \
  | zig build run -- from-json -              # server web-01 port=8080
zig build run -- from-json --version 1 ir.json
```

Use `zig build test` to run module tests plus the vendored KDL v1 and v2
conformance suites, round-trip checks, allocation-failure tests, and fuzz
smoke tests.

## Nix settings format (`formats.kdl`)

`nix/formats.nix` provides a `pkgs.formats.*`-style settings format for NixOS
modules. It is IFD-free: Nix lowers the attrset to a JSON node tree at eval
time and `kdl from-json` renders it at build time.

```nix
formats = import ./nix/formats.nix {
  inherit lib pkgs;
  kdl = kdl-zig-package; # e.g. self.packages.${system}.default
};
settingsFormat = formats.kdl { version = 2; }; # version defaults to 2

# In a module:
options.programs.foo.settings = lib.mkOption {
  type = settingsFormat.type;
  default = { };
};
config.xdg.configFile."foo/config.kdl".source =
  settingsFormat.generate "config.kdl" cfg.settings;
```

Mapping conventions (see `nix/formats.nix` for the full reference):

```nix
{
  theme = "dark";                              # theme dark
  size = [ 800 600 ];                          # size 800 600
  prefer-no-csd = [ ];                         # prefer-no-csd  (bare node)
  missing = null;                              # missing #null
  output = {                                   # output HDMI-1 scale=2.0 { mode "1920x1080" }
    _args = [ "HDMI-1" ];
    _props.scale = 2.0;
    mode = "1920x1080"; # Cannot mix with _children
  };
  window-rule = [ { match = "a"; } { match = "b"; } ]; # repeated node
  spawn-at-startup = [ [ "waybar" ] [ "mako" ] ];      # repeated, args only
  binds._children = [ { z = 1; } { a = 2; } ]; # ordered children
}
```

Plain keys in a body are emitted sorted by name; use `_children` when sibling
order matters. Keys starting with `_` are reserved. To wire the tests into the
flake: `checks.<system>.formats = import ./nix/formats-tests.nix { ... };`
with the same arguments as `formats.nix`.
