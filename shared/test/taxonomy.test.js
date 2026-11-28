import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { validateTaxonomy, assertTaxonomy, activeTags, claudeTags, computedTags, tagIndex, GROUPS } from "../taxonomy.js";

const load = () => JSON.parse(readFileSync(new URL("../../taxonomy/v1.0.json", import.meta.url), "utf8"));

test("v1.0 is valid", () => {
  assert.deepEqual(validateTaxonomy(load()), []);
});

test("v1.0 has the 180 tags agreed in the spec, in six groups", () => {
  const tax = load();
  assert.equal(tax.version, "1.0");
  assert.equal(tax.tags.length, 180);
  const perGroup = Object.fromEntries(GROUPS.map((g) => [g, tax.tags.filter((t) => t.group === g).length]));
  assert.deepEqual(perGroup, { food: 42, origin: 11, atmos: 35, design: 37, format: 32, occasion: 23 });
});

test("only origin.rare_in_london is computed, so Claude scores 179 tags", () => {
  const tax = load();
  assert.deepEqual(computedTags(tax).map((t) => t.id), ["origin.rare_in_london"]);
  assert.equal(claudeTags(tax).length, 179);
  assert.equal(activeTags(tax).length, 180);
});

test("spot checks against the spec", () => {
  const idx = tagIndex(load());
  assert.deepEqual(idx.get("food.wood_fired"), {
    id: "food.wood_fired", group: "food", type: "flag", means: "A wood oven or grill does the main cooking",
    best_sources: ["P", "V", "T"], status: "active", added_in: "1.0",
  });
  assert.equal(idx.get("atmos.candlelit").type, "scale");
  assert.equal(idx.get("format.walk_in_only").type, "flag");
  assert.deepEqual(idx.get("format.food_hall_stall").best_sources, ["F", "T"]);
  assert.deepEqual(idx.get("occasion.date_night").best_sources, ["T", "P"]);
});

test("retired tags drop out of matching but stay in the file", () => {
  const tax = load();
  tax.tags[0].status = "retired";
  assert.deepEqual(validateTaxonomy(tax), []);
  assert.equal(activeTags(tax).length, 179);
  assert.equal(claudeTags(tax).length, 178);
});

test("catches the mistakes a hand edit could make", () => {
  const cases = [
    [(t) => t.tags.push({ ...t.tags[0] }), /duplicate id/],
    [(t) => (t.tags[0].id = "atmos.smoky"), /does not match group/],
    [(t) => (t.tags[0].id = "Food.Smoky"), /lower case/],
    [(t) => (t.tags[0].type = "number"), /type must be/],
    [(t) => (t.tags[0].best_sources = ["X"]), /unknown source X/],
    [(t) => (t.tags[0].best_sources = []), /needs best_sources/],
    [(t) => (t.tags[0].means = ""), /means is missing/],
    [(t) => (t.groups = t.groups.slice(1)), /groups must be/],
    [(t) => (t.version = "1"), /version must look like/],
    [(t) => (t.version = "1.1"), /history must log version 1.1/],
  ];
  for (const [mutate, expected] of cases) {
    const tax = load();
    mutate(tax);
    assert.throws(() => assertTaxonomy(tax), expected);
  }
});
