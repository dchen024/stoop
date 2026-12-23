import { filtersFromRoute } from "@/lib/home-path";
import { HomeView } from "../../../../home-view";

// The homepage with filters, rewritten here from /?c=…&open=0&sort=… by middleware so each
// view can be cached. Not linked directly; the visible URL keeps the query string.
export const revalidate = 900;
export function generateStaticParams() {
  return [];
}

type Params = Promise<{ category: string; show: string; sort: string }>;

export default async function ExplorePage({ params }: { params: Params }) {
  return <HomeView {...filtersFromRoute(await params)} />;
}
