// Types for JSON columns the schema only knows as `jsonb` (spec/03, Types for
// JSON columns). The types themselves are generated from
// shared/json-shapes.json into generated/json-shapes.ts; this file applies them
// to results and adds the camelCase copies of the few snake_case keys.

import { storedKeys, type JsonColumns } from "../generated/json-shapes.ts";

export type {
  CachedAuthor,
  CachedContributor,
  CachedFeaturedSeries,
  CachedGenre,
  CachedImage,
  CachedSeries,
  CachedTag,
  CachedTags,
  RatingCount,
} from "../generated/json-shapes.ts";

// Codegen can only map the `jsonb` scalar as a whole (to `unknown`), so the
// per-field types are applied on top of its output here.
/**
 * A generated result type with its `cached*` JSON columns (`cachedImage`,
 * `cachedContributors`, `cachedTags`, `cachedFeaturedSeries`, …) typed, at any
 * depth. The shapes are observed, not guaranteed: every field is optional, an
 * empty column arrives as `{}`, and keys stay as stored (plus the camelCase
 * copies `withIdiomaticKeys` adds).
 */
export type WithJsonColumns<T> =
  // A list: type each item.
  T extends readonly (infer Item)[]
    ? WithJsonColumns<Item>[]
    : // An object: type each field.
      T extends object
      ? { [Field in keyof T]: TypedField<Field, T[Field]> }
      : // Anything else (string, number, null) stays as it is.
        T;

/** A JSON column gets its type; any other field is searched for nested ones. */
type TypedField<Field, Value> = Field extends keyof JsonColumns
  ? JsonColumns[Field]
  : WithJsonColumns<Value>;

// Idiomatic keys (spec/03, Casing). A few JSON column types store snake_case
// keys. The SDK adds a camelCase copy of each, mapped per type in
// shared/json-shapes.json (`stored`), and keeps the stored key as a deprecated
// alias until a later release removes it. Every other key, and every other
// column, is left exactly as stored.

const imageKeys = storedKeys.CachedImage;
const contributorKeys = storedKeys.CachedContributor;
const seriesKeys = storedKeys.CachedSeries;

type Json = Record<string, unknown>;

function isObject(value: unknown): value is Json {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function copyKeys(target: unknown, keys: Record<string, string>): void {
  if (!isObject(target)) return;

  for (const [stored, idiomatic] of Object.entries(keys)) {
    if (stored in target && !(idiomatic in target)) target[idiomatic] = target[stored];
  }
}

function fixImage(image: unknown): void {
  copyKeys(image, imageKeys);
}

function fixContributors(contributors: unknown): void {
  if (!Array.isArray(contributors)) return;

  for (const contributor of contributors) {
    copyKeys(contributor, contributorKeys);
    if (isObject(contributor) && isObject(contributor.author)) fixImage(contributor.author.image);
  }
}

function fixFeaturedSeries(featured: unknown): void {
  if (isObject(featured)) copyKeys(featured.series, seriesKeys);
}

// The site stores the counts in whatever order the database grouped them.
function sortRatings(ratings: unknown): void {
  if (Array.isArray(ratings)) ratings.sort((a, b) => (isObject(a) && isObject(b) ? Number(a.rating) - Number(b.rating) : 0));
}

const columnFixes: Record<string, (column: unknown) => void> = {
  ratingsDistribution: sortRatings,
  cachedImage: fixImage,
  cachedHeaderImage: fixImage,
  cachedCover: fixImage,
  cachedContributors: fixContributors,
  cachedFeaturedSeries: fixFeaturedSeries,
};

/**
 * Adds the camelCase copies of snake_case keys inside JSON columns, in place,
 * anywhere in a response, and puts the ratings distribution lowest first.
 * `request()` runs it on every result.
 */
export function withIdiomaticKeys<T>(value: T): T {
  if (Array.isArray(value)) {
    for (const item of value) withIdiomaticKeys(item);
  } else if (isObject(value)) {
    for (const [field, inner] of Object.entries(value)) {
      const fix = columnFixes[field];
      if (fix) fix(inner);
      else withIdiomaticKeys(inner);
    }
  }

  return value;
}
