import { createServerClient } from "@supabase/ssr";
import { NextResponse, type NextFetchEvent, type NextRequest } from "next/server";
import { buildingIdFromPath, externalReferrerHost, recordEvent } from "@/lib/analytics/server";
import { categorySlug } from "@/lib/category-path";
import { homeRoute } from "@/lib/home-path";

// Refresh the Supabase session cookie on every request so Server Components see a valid user,
// and record page views server-side (so ad blockers don't hide them).
export async function middleware(request: NextRequest, event: NextFetchEvent) {
  const rewriteTo = buildingIssueRewrite(request) ?? homeRewrite(request);
  const pass = () => (rewriteTo ? NextResponse.rewrite(rewriteTo, { request }) : NextResponse.next({ request }));
  let response = pass();

  // Logged-out visitors (and every crawler) have no Supabase auth cookie, so there is no
  // session to refresh: skip the round trip to Supabase Auth.
  let userId: string | null = null;
  if (request.cookies.getAll().some((c) => c.name.startsWith("sb-") && c.name.includes("-auth-token"))) {
    const supabase = createServerClient(
      process.env.NEXT_PUBLIC_SUPABASE_URL!,
      process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY!,
      {
        cookies: {
          getAll: () => request.cookies.getAll(),
          setAll: (list) => {
            list.forEach(({ name, value }) => request.cookies.set(name, value));
            response = pass();
            list.forEach(({ name, value, options }) => response.cookies.set(name, value, options));
          },
        },
      },
    );
    const { data } = await supabase.auth.getUser();
    userId = data.user?.id ?? null;
  }

  if (isPageView(request)) {
    const path = request.nextUrl.pathname;
    const q = request.nextUrl.searchParams;
    event.waitUntil(
      recordEvent(
        request.headers,
        {
          name: "page_view",
          path,
          buildingId: buildingIdFromPath(path),
          userId,
          utm: { source: q.get("utm_source"), medium: q.get("utm_medium"), campaign: q.get("utm_campaign") },
        },
        externalReferrerHost(request.headers, request.nextUrl.hostname),
      ),
    );
  }
  return response;
}

// /building/:id?c=<category> -> /building/:id/issue/<slug>, so the filtered view is a
// cacheable route (see lib/category-path.ts). The browser keeps the ?c= URL.
function buildingIssueRewrite(request: NextRequest): URL | null {
  const c = request.nextUrl.searchParams.get("c");
  const m = /^\/building\/(\d{1,12})\/?$/.exec(request.nextUrl.pathname);
  if (!c || !m) return null;
  const slug = categorySlug(c);
  if (!slug) return null;
  const url = request.nextUrl.clone();
  url.pathname = `/building/${m[1]}/issue/${slug}`;
  url.search = "";
  return url;
}

// /?c=<category>&open=0&sort=<sort> -> /explore/…, for the same reason (see lib/home-path.ts).
function homeRewrite(request: NextRequest): URL | null {
  if (request.nextUrl.pathname !== "/") return null;
  const route = homeRoute(request.nextUrl.searchParams);
  if (!route) return null;
  const url = request.nextUrl.clone();
  url.pathname = route;
  url.search = "";
  return url;
}

// A full page load (not a prefetch, API call or auth redirect). Navigation inside the
// app is recorded by <PageViews /> in the browser, since Next.js may serve it from prefetched data.
function isPageView(request: NextRequest): boolean {
  if (request.method !== "GET") return false;
  const path = request.nextUrl.pathname;
  if (path.startsWith("/api/") || path.startsWith("/auth/") || path.startsWith("/admin") || path.startsWith("/monitoring")) {
    return false;
  }
  const h = request.headers;
  const prefetch =
    h.has("next-router-prefetch") ||
    h.get("purpose") === "prefetch" ||
    (h.get("sec-purpose") ?? "").includes("prefetch") ||
    h.has("x-middleware-prefetch");
  if (prefetch) return false;
  if (h.get("rsc") === "1") return false;
  const dest = h.get("sec-fetch-dest");
  return dest ? dest === "document" : (h.get("accept") ?? "").includes("text/html");
}

export const config = {
  matcher: [
    "/((?!_next/static|_next/image|favicon.ico|robots.txt|sitemap.xml|.*opengraph-image.*|.*\\.(?:svg|png|jpg|jpeg|gif|webp|ico|txt|xml)$).*)",
  ],
};
