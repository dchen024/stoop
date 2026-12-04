import type { MetadataRoute } from "next";
import { SITE_URL } from "@/lib/site";

export default function robots(): MetadataRoute.Robots {
  // Preview deployments share production's data; keep them out of search results.
  if (process.env.VERCEL_ENV && process.env.VERCEL_ENV !== "production") {
    return { rules: { userAgent: "*", disallow: "/" } };
  }
  return {
    // /building/ is blocked on purpose: Stoop doesn't rely on search traffic, and crawling
    // every building page is what used up the Vercel team's monthly CPU (see sitemap.ts).
    // Share-card images stay allowed so link previews (e.g. on X) still show them.
    rules: { userAgent: "*", allow: ["/", "/building/*/opengraph-image"], disallow: ["/building/", "/admin", "/api/", "/auth/", "/me", "/alerts", "/login"] },
    sitemap: `${SITE_URL}/sitemap.xml`,
  };
}
