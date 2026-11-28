// The facet taxonomy: checks for taxonomy/vX.Y.json and helpers for reading it.
//
// Plain ES module with no Node-only APIs, so Node jobs and Deno Edge Functions can both import it.
// The caller loads and parses the JSON file; this module never touches the file system.
// The taxonomy file is the single source of truth for tag IDs: the dossier prompt's taxonomy section
// and the output schema's tag enum are generated from it, never written by hand.

export const GROUPS = Object.freeze(["food", "origin", "atmos", "design", "format", "occasion"]);
export const TYPES = Object.freeze(["scale", "flag", "computed"]);
export const SOURCES = Object.freeze(["P", "V", "M", "T", "F"]);
export const STATUSES = Object.freeze(["active", "retired"]);
export const SCALE_STEPS = Object.freeze([0, 0.25, 0.5, 0.75, 1]);

const TAG_ID = /^([a-z]+)\.[a-z][a-z0-9_]*$/;
const VERSION = /^\d+\.\d+$/;

/**
 * Check a parsed taxonomy file. Returns a list of problems; an empty list means it is valid.
 * @param {any} tax
 * @returns {string[]}
 */
export function validateTaxonomy(tax) {
  const errors = [];
  if (!tax || typeof tax !== "object") return ["taxonomy is not an object"];
  if (!VERSION.test(String(tax.version ?? ""))) errors.push(`version must look like 1.0, got ${JSON.stringify(tax.version)}`);

  const groupIds = Array.isArray(tax.groups) ? tax.groups.map((g) => g?.id) : [];
  if (groupIds.join() !== GROUPS.join()) errors.push(`groups must be ${GROUPS.join(", ")} in that order`);

  if (!Array.isArray(tax.tags) || tax.tags.length === 0) return [...errors, "tags must be a non-empty list"];
  const seen = new Set();
  for (const [i, t] of tax.tags.entries()) {
    const where = `tag ${i} (${t?.id ?? "no id"})`;
    const m = TAG_ID.exec(String(t?.id ?? ""));
    if (!m) { errors.push(`${where}: id must be group.name in lower case`); continue; }
    if (seen.has(t.id)) errors.push(`${where}: duplicate id`);
    seen.add(t.id);
    if (m[1] !== t.group) errors.push(`${where}: id prefix ${m[1]} does not match group ${t.group}`);
    if (!GROUPS.includes(t.group)) errors.push(`${where}: unknown group ${t.group}`);
    if (!TYPES.includes(t.type)) errors.push(`${where}: type must be one of ${TYPES.join(", ")}`);
    if (typeof t.means !== "string" || t.means.trim().length < 3) errors.push(`${where}: means is missing`);
    if (!STATUSES.includes(t.status)) errors.push(`${where}: status must be active or retired`);
    if (!VERSION.test(String(t.added_in ?? ""))) errors.push(`${where}: added_in must be a version`);
    if (!Array.isArray(t.best_sources)) errors.push(`${where}: best_sources must be a list`);
    else {
      for (const s of t.best_sources) if (!SOURCES.includes(s)) errors.push(`${where}: unknown source ${s}`);
      if (t.type !== "computed" && t.best_sources.length === 0) errors.push(`${where}: a Claude-scored tag needs best_sources`);
      if (new Set(t.best_sources).size !== t.best_sources.length) errors.push(`${where}: repeated source`);
    }
  }
  if (!Array.isArray(tax.history) || !tax.history.some((h) => h?.version === tax.version)) {
    errors.push(`history must log version ${tax.version}`);
  }
  return errors;
}

/** Throws with every problem listed if the taxonomy is invalid; returns it otherwise. */
export function assertTaxonomy(tax) {
  const errors = validateTaxonomy(tax);
  if (errors.length) throw new Error(`invalid taxonomy:\n- ${errors.join("\n- ")}`);
  return tax;
}

/** Tags in use for matching, in taxonomy order. Retired tags keep their data but are not used. */
export const activeTags = (tax) => tax.tags.filter((t) => t.status === "active");

/** Tags Claude scores in a dossier: active and not computed. Order is the order Claude writes them. */
export const claudeTags = (tax) => activeTags(tax).filter((t) => t.type !== "computed");

/** Tags filled by our own code, never by Claude. */
export const computedTags = (tax) => activeTags(tax).filter((t) => t.type === "computed");

/** Map from tag ID to tag, for lookups. */
export const tagIndex = (tax) => new Map(tax.tags.map((t) => [t.id, t]));
