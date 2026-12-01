// Reads of many records by id, shared by every resource's getMany.
import { client as constants } from "../generated/client.ts";
import type { CappedQuery } from "./page.ts";

/**
 * Records in the order of `ids`; ids that don't exist are skipped. Each id is
 * asked for once, at most the query's row cap at a time: the API cuts a longer
 * answer without an error, and the ids it cut would look like missing ones.
 */
export async function manyById<T extends { id: number }>(
  query: CappedQuery,
  ids: number[],
  fetch: (ids: number[]) => Promise<T[]>,
): Promise<T[]> {
  const distinct = [...new Set(ids)];
  const cap = constants.limits.rowCaps[query];
  const byId = new Map<number, T>();

  for (let start = 0; start < distinct.length; start += cap) {
    const records = await fetch(distinct.slice(start, start + cap));
    for (const record of records) byId.set(record.id, record);
  }

  // The API returns them in its own order; put them back in the caller's.
  const inOrder = ids.map((id) => byId.get(id));
  return inOrder.filter((record): record is T => record !== undefined);
}
