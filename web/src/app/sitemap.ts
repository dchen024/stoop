import type { MetadataRoute } from "next";
import { SITE_URL } from "@/lib/site";

// Building pages are deliberately left out (and blocked in robots.ts): crawlers walking
// ~45k of them used up the Vercel Hobby team's monthly CPU and paused every project on it.
export default function sitemap(): MetadataRoute.Sitemap {
  const now = new Date();
  return [
    { url: SITE_URL, lastModified: now, changeFrequency: "hourly", priority: 1 },
    { url: `${SITE_URL}/status`, lastModified: now, changeFrequency: "hourly", priority: 0.3 },
    { url: `${SITE_URL}/privacy`, changeFrequency: "yearly", priority: 0.1 },
    { url: `${SITE_URL}/terms`, changeFrequency: "yearly", priority: 0.1 },
  ];
}
