# formats.kdl
# settings format kiểu `pkgs.formats.*` cho KDL, sinh file qua
# `kdl from-json` (không IFD: mọi thứ chạy lúc build derivation).
#
# Cách dùng:
#
#     formats = import ./nix/formats.nix { inherit lib pkgs; kdl = <package kdl-zig>; };
#     settingsFormat = formats.kdl { version = 2; };
#     settingsFormat.type       # cho mkOption
#     settingsFormat.generate "config.kdl" cfg.settings
#
# Convention ánh xạ attrset → KDL (một nguồn sự thật, nằm trọn trong file này;
# CLI chỉ nhận IR tường minh `[{ name, args, props, children }]`):
#
#     theme = "dark";                  →  theme dark
#     size = [ 800 600 ];              →  size 800 600
#     flag = [ ];                      →  flag
#     block = { };                     →  block {}              (block rỗng)
#     output = { scale = 2.0; }        →  output { scale 2 }
#     input = {                        →  input tv key=val { child 1 }
#       _.args = [ "tv" ];
#       _.props = { key = "val"; };
#       child = 1;
#     };
#     rule = [ { a = 1; } { b = 2; } ] →  rule { a 1 }
#                                         rule { b 2 }        (node lặp)
#     spawn = [ [ "x" ] [ "y" "-v" ] ] →  spawn x
#                                         spawn y -v          (lặp, chỉ args)
#     ordered = {                      →  ordered { b 2; a 1 }
#       _.children = [ { b = 2; } { a = 1; } ];
#     };
#
# Key thường trong một body được emit theo thứ tự sort tên; cần thứ tự khác thì
# dùng `_.children` (không trộn `_.children` với key thường trong cùng body).
# `null` → `#null` (v1: `null`); muốn "không emit" thì đừng set key (mkIf).
#
# Chỉ đúng key `_` bị chiếm cho convention, và nó phải là attrset mang ít nhất
# một trong `args`/`props`/`children` — mọi dạng khác của `_` là lỗi chứ không
# âm thầm thành node name. Nhờ vậy mọi tên node khác đều viết được nguyên văn,
# kể cả tên bắt đầu bằng `_` (`_JAVA_AWT_WM_NONREPARENTING = "1"`). Ba tên
# `_args`/`_props`/`_children` của convention cũ bị từ chối kèm chỉ dẫn, để một
# config chưa migrate không lặng lẽ emit node rác.
#
# Block rỗng (`foo {}`, khác `foo` trần với niri) chỉ tồn tại ở KDL v1: canonical
# form của v2 bỏ block rỗng đi, nên ở v2 `foo = { }` và `foo = [ ]` ra như nhau.
{ lib, pkgs, kdl }:
let
  inherit (builtins) isBool isInt isFloat isString isPath isList isAttrs typeOf;

  isScalar = v: v == null || isBool v || isInt v || isFloat v || isString v || isPath v;

  fail = loc: msg: throw "formats.kdl: ${loc}: ${msg}";

  # Key duy nhất bị chiếm, và ba tên của convention cũ — giữ lại làm bẫy để
  # config chưa migrate báo lỗi thay vì emit `_args "tv"` như một node thật.
  conventionKey = "_";
  conventionFields = [ "args" "props" "children" ];
  legacyKeys = [ "_args" "_props" "_children" ];

  # `children` chỉ đi vào IR khi node thật sự có block: `from-json` hiểu field
  # có mặt là có block, kể cả khi rỗng.
  mkNode = name: args: props: children: block:
    { inherit name; }
    // lib.optionalAttrs (args != [ ]) { inherit args; }
    // lib.optionalAttrs (props != { }) { inherit props; }
    // lib.optionalAttrs block { inherit children; };

  checkScalarList = loc: vs:
    lib.imap0 (
      i: v: if isScalar v then v else fail "${loc}[${toString i}]" "expected a scalar, got ${typeOf v}"
    ) vs;

  checkScalarAttrs = loc: vs:
    lib.mapAttrs (
      k: v: if isScalar v then v else fail "${loc}.${k}" "expected a scalar, got ${typeOf v}"
    ) vs;

  # body attrset (của một node, hoặc toàn document) → { args, props, children, block }
  lowerBody = loc: body:
    let
      stale = lib.filter (k: body ? ${k}) legacyKeys;
      hasConvention = body ? ${conventionKey};
      convention = body.${conventionKey} or { };
      given = if hasConvention && isAttrs convention then lib.attrNames convention else [ ];
      unknown = lib.subtractLists conventionFields given;
      args = convention.args or [ ];
      props = convention.props or { };
      ordered = convention.children or [ ];
      named = removeAttrs body [ conventionKey ];
      # Có block khi có node con, khi `_.children` được set tường minh (dù
      # rỗng), hoặc khi body rỗng hoàn toàn — `foo = { }` là cách viết `foo {}`.
      block = named != { } || (convention ? children) || body == { };
    in
    if stale != [ ] then
      fail "${loc}.${lib.head stale}"
        "`${lib.head stale}` is no longer reserved; use `_.${lib.removePrefix "_" (lib.head stale)}`"
    else if hasConvention && (!isAttrs convention || lib.isDerivation convention) then
      fail "${loc}._" "`_` is reserved for the mapping convention: expected an attrset, got ${typeOf convention}"
    else if hasConvention && given == [ ] then
      fail "${loc}._" "`_` is reserved for the mapping convention: expected at least one of args/props/children"
    else if unknown != [ ] then
      fail "${loc}._.${lib.head unknown}" "unknown key, `_` only takes args/props/children"
    else if !isList args then
      fail "${loc}._.args" "expected a list, got ${typeOf args}"
    else if !isAttrs props || lib.isDerivation props then
      fail "${loc}._.props" "expected an attrset, got ${typeOf props}"
    else if !isList ordered then
      fail "${loc}._.children" "expected a list, got ${typeOf ordered}"
    else if ordered != [ ] && named != { } then
      fail "${loc}._.children" "`_.children` cannot be mixed with plain keys in the same body"
    else
      {
        inherit block;
        args = checkScalarList "${loc}._.args" args;
        props = checkScalarAttrs "${loc}._.props" props;
        children =
          if convention ? children then
            lib.concatLists (
              lib.imap0 (
                i: elem:
                if isAttrs elem && !lib.isDerivation elem then
                  lowerNodesOnly "${loc}._.children[${toString i}]" elem
                else
                  fail "${loc}._.children[${toString i}]" "expected an attrset (node name → value), got ${typeOf elem}"
              ) ordered
            )
          else
            lib.concatLists (lib.mapAttrsToList (name: lowerNamed loc name) named);
      };

  # body chỉ mang node, không có chỗ cho args/props: toàn document, và mỗi phần
  # tử của `_.children`.
  lowerNodesOnly = loc: body:
    let
      b = lowerBody loc body;
    in
    if b.args != [ ] || b.props != { } then
      fail "${loc}._" "`_.args`/`_.props` only apply inside a node"
    else
      b.children;

  # một cặp (tên, giá trị) → list node IR (list vì node có thể lặp)
  lowerNamed =
    parentLoc: name: value:
    let
      loc = "${parentLoc}.${name}";
    in
    if isScalar value then
      [ (mkNode name [ value ] { } [ ] false) ]
    else if isList value then
      lowerListNamed loc name value
    else if isAttrs value && !lib.isDerivation value then
      let
        b = lowerBody loc value;
      in
      [ (mkNode name b.args b.props b.children b.block) ]
    else
      fail loc "unsupported value type: ${typeOf value}";

  lowerListNamed =
    loc: name: value:
    let
      isBody = v: isAttrs v && !lib.isDerivation v;
    in
    if value == [ ] then
      [ (mkNode name [ ] { } [ ] false) ]
    else if lib.all isScalar value then
      [ (mkNode name (checkScalarList loc value) { } [ ] false) ]
    else if lib.all isBody value then
      lib.imap0 (
        i: body:
        let
          b = lowerBody "${loc}[${toString i}]" body;
        in
        mkNode name b.args b.props b.children b.block
      ) value
    else if lib.all isList value then
      lib.imap0 (i: elem: mkNode name (checkScalarList "${loc}[${toString i}]" elem) { } [ ] false) value
    else
      fail loc "list mixes scalars/attrsets/lists; use one kind per list";

  lowerDocument =
    loc: value:
    if !isAttrs value || lib.isDerivation value then
      fail loc "top level must be an attrset (node name → value), got ${typeOf value}"
    else if value ? _args || value ? _props then
      fail loc "a document has no args/props — `_args`/`_props` only apply inside a node"
    else if value ? _args || value ? _props then
      fail loc "a document has no args/props, `_args`/`_props` only apply inside a node"
    else
      lowerNodesOnly loc value;
in
{
  kdl =
    { version ? 2 }:
    if version != 1 && version != 2 then
      throw "formats.kdl: version must be 1 or 2, got: ${lib.generators.toPretty { } version}"
    else
      {
        type =
          let
            valueType =
              (lib.types.nullOr (
                lib.types.oneOf [
                  lib.types.bool
                  lib.types.int
                  lib.types.float
                  lib.types.str
                  lib.types.path
                  (lib.types.attrsOf valueType)
                  (lib.types.listOf valueType)
                ]
              ))
              // {
                description = "KDL v${toString version} value";
              };
          in
          lib.types.attrsOf valueType;

        generate =
          name: value:
          pkgs.runCommand name
            {
              nativeBuildInputs = [ kdl ];
              ir = builtins.toJSON (lowerDocument name value);
              passAsFile = [ "ir" ];
            }
            ''
              kdl from-json --version ${toString version} "$irPath" > "$out"
              kdl check "$out"
            '';
      };
}
