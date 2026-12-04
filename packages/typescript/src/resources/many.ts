// Reads of many records by id, shared by every resource's getMany.
import { client as constants } from "../generated/client.ts";
import type { CappedQuery } from "./page.ts";

/** Records read by id, and the ids the API had nothing for. */
export interface Found<T> {
  /** In the order you passed their ids. */
  items: T[];

  /**
   * Ids the API answered without a record for, each once. That isn't an error.
   * A request that fails throws instead, so an id is never here because of a
   * dropped connection.
   */
  missing: number[];
}

/**
 * Looks records up by id. Each id is asked for once, at most the query's row
 * cap at a time: the API cuts a longer answer without an error, and the ids it
 * cut would look like missing ones.
 */
export async function manyById<T extends { id: number }>(
  query: CappedQuery,
  ids: number[],
  fetch: (ids: number[]) => Promise<T[]>,
): Promise<Found<T>> {
  const distinct = [...new Set(ids)];
  const cap = constants.limits.rowCaps[query];
  const byId = new Map<number, T>();

  for (let start = 0; start < distinct.length; start += cap) {
    const records = await fetch(distinct.slice(start, start + cap));
    for (const record of records) byId.set(record.id, record);
  }

  // The API returns them in its own order; put them back in the caller's.
  const inOrder = ids.map((id) => byId.get(id));

  return {
    items: inOrder.filter((record): record is T => record !== undefined),
    missing: distinct.filter((id) => !byId.has(id)),
  };
}
