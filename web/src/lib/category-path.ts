// Building pages are cached, so they can't read ?c= (search params force a page to render
// on every request). Middleware rewrites /building/:id?c=<category> to
// /building/:id/issue/<slug> instead. The slug is base64url so categories with "/" in
// them (e.g. "HEAT/HOT WATER") stay one path segment. Runs in Edge and Node.

export function categorySlug(category: string): string | null {
  try {
    return btoa(category).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  } catch {
    return null; // not Latin-1; no real category is, so the filter is simply dropped
  }
}

export function categoryFromSlug(slug: string): string | null {
  try {
    const b64 = slug.replace(/-/g, "+").replace(/_/g, "/");
    return atob(b64 + "=".repeat((4 - (b64.length % 4)) % 4));
  } catch {
    return null;
  }
}
