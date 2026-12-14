// Catalog reads through the books resource, against a real API.
import { expect, it } from "vitest";
import { describeLive, liveClient, target } from "./setup.ts";

describeLive(`books (${target})`, () => {
  const client = liveClient();

  it("get, getBySlug and getMany agree, and getMany keeps order", async () => {
    const bySlug = await client.books.getBySlug("project-hail-mary");
    expect(bySlug?.title).toBe("Project Hail Mary");
    const byId = await client.books.get(bySlug!.id);
    expect(byId?.id).toBe(bySlug!.id);
    expect(byId?.contributions.some((c) => c.author?.name === "Andy Weir")).toBe(true);

    const trending = await client.books.trending({ limit: 3 });
    const ids = [bySlug!.id, ...trending.items.map((b) => b.id)].reverse();
    const found = await client.books.getMany([...ids, 2_000_000_000]);
    expect(found.items.map((b) => b.id)).toEqual(ids);
    expect(found.missing).toEqual([2_000_000_000]);
  });

  it("editions and findByIsbn find the same edition", async () => {
    const { items } = await client.books.editions((await client.books.getBySlug("project-hail-mary"))!.id, { limit: 10 });
    const edition = items.find((e) => e.isbn13)!;
    const found = await client.books.findByIsbn([` ${edition.isbn13!.slice(0, 3)}-${edition.isbn13!.slice(3)} `]);
    expect(found.map((e) => e.id)).toContain(edition.id);
    expect(found[0]?.book.title).toBe("Project Hail Mary");
  });

  it("trending returns books", async () => {
    const { items } = await client.books.trending({ duration: "all", limit: 5 });
    expect(items.length).toBeGreaterThan(0);
    expect(items[0]?.title).toBeTruthy();
  });

  it("growth pages through the ranking with each book attached", async () => {
    const first = await client.books.growth({ limit: 3 });
    const next = await client.books.growth({ limit: 3, offset: 3 });

    // A dev database without snapshots has an empty ranking; the page is still well formed.
    expect(first.limit).toBe(3);
    if (first.items.length === 0) return;

    expect(first.asOf).toMatch(/^\d{4}-\d{2}-\d{2}$/);
    expect(first.items.every((g) => g.book.title && g.gained === g.currentCount - g.startCount)).toBe(true);

    const firstIds = first.items.map((g) => g.book.id);
    expect(next.items.some((g) => firstIds.includes(g.book.id))).toBe(false);
  });
});
