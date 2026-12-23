import { HomeView } from "./home-view";

// Cached and rebuilt in the background at most every 15 minutes (the HPD sync interval).
// Filtered views (/?c=…) are rewritten to /explore/… by middleware.
export const revalidate = 900;

export default function Home() {
  return <HomeView category={null} openOnly sort="complaints" />;
}
