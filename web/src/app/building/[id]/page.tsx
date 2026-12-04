import type { Metadata } from "next";
import { BuildingView, buildingMetadata } from "./building-view";

// Cached and rebuilt in the background at most every 15 minutes (the HPD sync interval).
// Pages are built on first visit, not at deploy time.
export const revalidate = 900;
export function generateStaticParams() {
  return [];
}

type Params = Promise<{ id: string }>;

export async function generateMetadata({ params }: { params: Params }): Promise<Metadata> {
  return buildingMetadata(Number((await params).id));
}

export default async function BuildingPage({ params }: { params: Params }) {
  return <BuildingView buildingId={Number((await params).id)} category={null} />;
}
