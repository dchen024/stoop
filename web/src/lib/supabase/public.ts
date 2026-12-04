import { createClient } from "@supabase/supabase-js";
import type { Database } from "@/lib/database.types";

// Matches the HPD sync interval (pg_cron every 15 minutes).
export const PUBLIC_REVALIDATE_SECONDS = 900;

// A cookie-free client for public data. Reading cookies would force a page to render on
// every request; with this client a page can be cached and rebuilt in the background.
// Only use it for rows the anon role may read anyway (RLS still applies).
export function createPublicClient() {
  return createClient<Database>(process.env.NEXT_PUBLIC_SUPABASE_URL!, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY!, {
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    global: {
      fetch: (input, init) => fetch(input, { ...init, next: { revalidate: PUBLIC_REVALIDATE_SECONDS } }),
    },
  });
}
