#!/usr/bin/env node
// Generates Swift response types from .operations/ (camelCased) and the frozen
// schema snapshot. Runs as part of `pnpm codegen`, after case-operations.
//   fragments  → one top-level struct each (BookSummary, Me, …)
//   operations → <Name>Query / <Name>Mutation, plus a typed handle in Operations
//
// The schema has no unions or interfaces and the operations use no type
// conditions or directives, so every selection set maps to exactly one struct.
// Rules:
//   - A selection set that is only `...Fragment` uses the fragment's struct.
//   - Anything else becomes a nested struct with fragment fields flattened in.
//   - Nullable fields are optionals; jsonb `cached*` columns get the types
//     generated from shared/json-shapes.json (Generated/JSONShapes.swift).
import { readFileSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { walk } from "../../../scripts/lib.mjs";

const require = createRequire(new URL("../../../package.json", import.meta.url));
const { buildSchema, parse, print, visit, Kind, isNonNullType, isListType, isScalarType, isEnumType, isObjectType } = require("graphql");

const root = new URL("../", import.meta.url);
const schema = buildSchema(readFileSync(new URL("../../api-snapshot/schema.graphql", root), "utf8"));

const SCALARS = {
  Int: "Int",
  Float: "Double",
  String: "String",
  Boolean: "Bool",
  ID: "String",
  bigint: "Int",
  citext: "String",
  date: "String",
  float8: "Double",
  json: "JSONValue",
  jsonb: "JSONValue",
  numeric: "Double",
  smallint: "Int",
  timestamp: "String",
  timestamptz: "String",
};

// Which type each JSON column gets, by field name, from shared/json-shapes.json
// (the same table TS generates as JsonColumns). Two Swift-only choices on top:
// the ratings get the sorting RatingsDistribution wrapper (Core/JSONColumns.swift),
// and the similar-book ids decode null items instead of failing on one.
const SWIFT_COLUMNS = { ratingsDistribution: "RatingsDistribution", cachedSimilarBookIds: "[Int?]" };
const SHAPE_SCALARS = { int: "Int", float: "Double", string: "String", boolean: "Bool" };
const shapeType = (expression) => (expression.endsWith("[]") ? `[${shapeType(expression.slice(0, -2))}]` : SHAPE_SCALARS[expression] ?? expression);

const jsonShapes = JSON.parse(readFileSync(new URL("../../shared/json-shapes.json", root), "utf8"));
const JSON_COLUMNS = Object.fromEntries(
  Object.entries(jsonShapes.columns)
    .filter(([name]) => !name.startsWith("$"))
    .map(([name, column]) => [name, SWIFT_COLUMNS[name] ?? shapeType(typeof column === "string" ? column : column.type)]),
);

// Names a nested struct may not take: they would shadow types the generated code uses.
const RESERVED_TYPES = new Set(["String", "Int", "Double", "Bool", "Data", "Date", "URL", "JSONValue", "Optional", "Array", "Operation", "Type", "Self", "Protocol"]);
const KEYWORDS = new Set(["default", "public", "private", "internal", "case", "class", "struct", "enum", "protocol", "extension", "func", "let", "var", "in", "is", "as", "self", "super", "init", "deinit", "return", "if", "else", "for", "while", "repeat", "switch", "break", "continue", "import", "operator", "static", "subscript", "where", "throw", "throws", "try", "catch", "true", "false", "nil", "any", "some", "fileprivate", "open", "typealias", "associatedtype", "guard", "defer", "do", "fallthrough", "inout", "Type"]);
const ident = (name) => (KEYWORDS.has(name) ? `\`${name}\`` : name);
const pascal = (s) => s.replace(/(^|_)([a-z0-9])/g, (_, __, c) => c.toUpperCase()).replace(/^[a-z]/, (c) => c.toUpperCase());
const singular = (s) => (/series$/i.test(s) ? s : s.endsWith("ies") ? s.slice(0, -3) + "y" : /[^su]s$/.test(s) ? s.slice(0, -1) : s);

// Load documents ----------------------------------------------------------------
const fragments = new Map();
const operations = [];
for (const file of walk(new URL(".operations/", root).pathname).sort()) {
  for (const def of parse(readFileSync(file, "utf8")).definitions) {
    if (def.kind === Kind.FRAGMENT_DEFINITION) fragments.set(def.name.value, def);
    if (def.kind === Kind.OPERATION_DEFINITION) operations.push(def);
  }
}

// Field collection --------------------------------------------------------------
// Merges every selection (fields, fragment spreads) into one ordered map by
// response key, keeping each field's own sub-selections to merge further down.
function collect(selectionSets, parentType, into = new Map()) {
  for (const set of selectionSets) {
    for (const sel of set.selections) {
      if (sel.kind === Kind.FRAGMENT_SPREAD) {
        const fragment = fragments.get(sel.name.value);
        if (!fragment) throw new Error(`Unknown fragment ${sel.name.value}`);
        collect([fragment.selectionSet], parentType, into);
        continue;
      }
      if (sel.kind !== Kind.FIELD) throw new Error(`Unsupported selection ${sel.kind} (inline fragments need a generator change)`);

      const key = sel.alias?.value ?? sel.name.value;
      const type = sel.name.value === "__typename" ? schema.getType("String") : parentType.getFields()[sel.name.value]?.type;
      if (!type) throw new Error(`${parentType.name} has no field ${sel.name.value}`);

      const entry = into.get(key) ?? { key, type, subsets: [] };
      if (sel.selectionSet) entry.subsets.push(sel.selectionSet);
      into.set(key, entry);
    }
  }
  return into;
}

const onlySpread = (subsets) =>
  subsets.length === 1 && subsets[0].selections.length === 1 && subsets[0].selections[0].kind === Kind.FRAGMENT_SPREAD
    ? subsets[0].selections[0].name.value
    : undefined;

// Struct rendering --------------------------------------------------------------
function renderStruct(name, selectionSets, parentType, indent, doc) {
  const pad = "    ".repeat(indent);
  const fields = collect(selectionSets, parentType);
  const nested = [];
  const taken = new Set([name]);
  const lines = [];

  for (const field of fields.values()) {
    const swiftType = renderType(field, field.type, nested, taken, indent + 1);
    lines.push(`${pad}    public let ${ident(field.key)}: ${swiftType}`);
  }

  let out = doc ? `${pad}/// ${doc}\n` : "";
  out += `${pad}public struct ${name}: Decodable, Sendable, Hashable {\n${lines.join("\n")}\n`;
  for (const n of nested) out += `\n${n}`;
  return `${out}${pad}}\n`;
}

function renderType(field, type, nested, taken, indent) {
  if (isNonNullType(type)) return renderInner(field, type.ofType, nested, taken, indent);
  return `${renderInner(field, type, nested, taken, indent)}?`;
}

function renderInner(field, type, nested, taken, indent) {
  if (isListType(type)) return `[${renderType(field, type.ofType, nested, taken, indent)}]`;
  if (isScalarType(type)) {
    if ((type.name === "json" || type.name === "jsonb") && JSON_COLUMNS[field.key]) return JSON_COLUMNS[field.key];
    return SCALARS[type.name] ?? "JSONValue";
  }
  if (isEnumType(type)) return "String";
  if (!isObjectType(type)) throw new Error(`Unsupported type ${type}`);

  const fragment = onlySpread(field.subsets);
  if (fragment) return fragment;

  let name = pascal(singular(field.key));
  if (RESERVED_TYPES.has(name) || fragments.has(name)) name += "Item";
  while (taken.has(name)) name += "_";
  taken.add(name);
  nested.push(renderStruct(name, field.subsets, type, indent));
  return name;
}

// Output ------------------------------------------------------------------------
let out = `// Generated by scripts/gen-types.mjs from .operations and api-snapshot/schema.graphql. Do not edit.

`;
for (const [name, def] of [...fragments].sort(([a], [b]) => a.localeCompare(b))) {
  out += renderStruct(name, [def.selectionSet], schema.getType(def.typeCondition.name.value), 0, `Fragment \`${name}\` on \`${def.typeCondition.name.value}\`.`) + "\n";
}

const resultName = (op) => `${op.name.value}${op.operation === "mutation" ? "Mutation" : "Query"}`;
for (const op of operations.sort((a, b) => a.name.value.localeCompare(b.name.value))) {
  const rootType = op.operation === "mutation" ? schema.getMutationType() : schema.getQueryType();
  out += renderStruct(resultName(op), [op.selectionSet], rootType, 0, `The data \`${op.name.value}\` returns.`) + "\n";
}

// Field selection ----------------------------------------------------------------
// shared/fields.json → Generated/Fields.swift: each selectable field's key path,
// and the GraphQL it adds to a request.
const selectable = JSON.parse(readFileSync(new URL("../../shared/fields.json", root), "utf8"));
const spreadsOf = (node, seen = new Set()) => {
  visit(node, {
    FragmentSpread: (spread) => {
      if (seen.has(spread.name.value)) return;
      seen.add(spread.name.value);
      spreadsOf(fragments.get(spread.name.value), seen);
    },
  });
  return [...seen].sort();
};
// A fragment's own fields with spreads of its type flattened in.
const ownFields = (fragment) =>
  fragment.selectionSet.selections.flatMap((sel) => (sel.kind === Kind.FRAGMENT_SPREAD ? ownFields(fragments.get(sel.name.value)) : [sel]));

let fieldsOut = `// Generated by scripts/gen-types.mjs from shared/fields.json. Do not edit.\n`;
const fragmentText = new Map();
for (const [type, { fragment, concise }] of Object.entries(selectable)) {
  if (type.startsWith("$")) continue;
  const fields = ownFields(fragments.get(fragment));
  const names = new Set(fields.map((field) => field.name.value));
  for (const name of concise) if (!names.has(name)) throw new Error(`fields.json: ${type} has no field ${name}`);

  const rows = fields.map((field) => {
    const key = field.alias?.value ?? field.name.value;
    const needs = spreadsOf(field);
    for (const name of needs) fragmentText.set(name, print(fragments.get(name)));
    return `        .init("${key}", \\.${ident(key)}, selection: #"""\n${print(field)}\n"""#, fragments: [${needs.map((n) => `"${n}"`).join(", ")}]${concise.includes(field.name.value) ? ", concise: true" : ""}),`;
  });
  // The concise record, a struct of its own: its fields are known when the call is made.
  const keyOf = (field) => field.alias?.value ?? field.name.value;
  const chosen = { selections: fields.filter((field) => concise.includes(field.name.value)) };
  const conciseStruct = renderStruct("Concise", [chosen], schema.getType(fragments.get(fragment).typeCondition.name.value), 1, `What a list row needs to show a ${type.toLowerCase()} and open it.`);
  const copied = chosen.selections.map((field) => `${keyOf(field)}: ${ident(keyOf(field))}`).join(", ");

  fieldsOut += `\n/// A ${type.toLowerCase()} with every field.\npublic typealias ${type} = ${fragment}\n\nextension ${fragment}: Selectable {\n    public static let fragmentName = "${fragment}"\n\n    public static let selectableFields: [SelectableField<${fragment}>] = [\n${rows.join("\n")}\n    ]\n\n${conciseStruct}\n    /// This ${type.toLowerCase()}'s concise fields, for views that take a \`${type}.Concise\`.\n    public var concise: Concise { Concise(${copied}) }\n}\n`;
}
fieldsOut += `\nenum SelectionFragments {\n    static let all: [String: String] = [\n${[...fragmentText].sort().map(([n, t]) => `        "${n}": #"""\n${t}\n"""#,`).join("\n")}\n    ]\n}\n`;
writeFileSync(new URL("Sources/Hardcover/Generated/Fields.swift", root), fieldsOut);

// Response shapes, for the conformance runner: the shared cases' responses leave
// out fields and use API names, so it fills them in as the server would answer.
const shapeOf = (selectionSets, parentType) => {
  const shape = {};
  for (const set of selectionSets)
    for (const sel of set.selections) {
      if (sel.kind === Kind.FRAGMENT_SPREAD) Object.assign(shape, shapeOf([fragments.get(sel.name.value).selectionSet], parentType));
      else {
        let type = parentType.getFields()[sel.name.value]?.type;
        if (!type) continue;
        const nullable = !isNonNullType(type);
        if (!nullable) type = type.ofType;
        const list = isListType(type);
        while (isListType(type) || isNonNullType(type)) type = type.ofType;
        const key = sel.alias?.value ?? sel.name.value;
        const swift = SCALARS[type.name];
        const json = type.name === "json" || type.name === "jsonb";
        const zero = list ? [] : json ? (/^\[|RatingsDistribution/.test(JSON_COLUMNS[key] ?? "") ? [] : {}) : swift === "Int" || swift === "Double" ? 0 : swift === "Bool" ? false : "";
        shape[key] = { api: sel.name.value, nullable, list, ...(sel.selectionSet ? { fields: shapeOf([sel.selectionSet], type) } : { zero }) };
      }
    }
  return shape;
};
const shapes = Object.fromEntries(operations.map((op) => [op.name.value, shapeOf([op.selectionSet], op.operation === "mutation" ? schema.getMutationType() : schema.getQueryType())]));
writeFileSync(new URL("Tests/HardcoverTests/shapes.json", root), JSON.stringify(shapes) + "\n");

const lowerFirst = (s) => s[0].toLowerCase() + s.slice(1);
out += `/// Every shared operation with its response type, e.g. \`client.request(TypedOperations.me)\`.
public enum TypedOperations {
${operations.map((op) => `    public static let ${ident(lowerFirst(op.name.value))} = TypedOperation<${resultName(op)}>(Operations.${ident(lowerFirst(op.name.value))})`).join("\n")}
}
`;

writeFileSync(new URL("Sources/Hardcover/Generated/Types.swift", root), out);
console.log(`Types: ${fragments.size} fragments, ${operations.length} operations → Sources/Hardcover/Generated/Types.swift`);
