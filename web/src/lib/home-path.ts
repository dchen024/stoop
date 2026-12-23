import { categoryFromSlug, categorySlug } from "@/lib/category-path";

// The homepage is cached, so (like building pages, see category-path.ts) it can't read its
// filters from the query string. Middleware rewrites /?c=<category>&open=0&sort=<sort> to
// /explore/<slug|all>/<open|season>/<sort>. Links and the address bar keep the ?c= form.

export const HOME_SORTS = ["complaints", "open", "days"] as const;
export type HomeFilters = { category: string | null; openOnly: boolean; sort: (typeof HOME_SORTS)[number] };

const toSort = (s: string | null) => HOME_SORTS.find((x) => x === s) ?? "complaints";

export function homeHref({ category, openOnly, sort }: HomeFilters): string {
  const q = new URLSearchParams();
  if (category) q.set("c", category);
  if (!openOnly) q.set("open", "0");
  if (sort !== "complaints") q.set("sort", sort);
  const qs = q.toString();
  return qs ? `/?${qs}` : "/";
}

/** The cached route for these search params, or null when they're the defaults (that's "/"). */
export function homeRoute(q: URLSearchParams): string | null {
  const c = q.get("c");
  const slug = (c && categorySlug(c)) || "all";
  const show = q.get("open") === "0" ? "season" : "open";
  const sort = toSort(q.get("sort"));
  if (slug === "all" && show === "open" && sort === "complaints") return null;
  return `/explore/${slug}/${show}/${sort}`;
}

export function filtersFromRoute(p: { category: string; show: string; sort: string }): HomeFilters {
  return {
    category: p.category === "all" ? null : categoryFromSlug(p.category),
    openOnly: p.show !== "season",
    sort: toSort(p.sort),
  };
}
