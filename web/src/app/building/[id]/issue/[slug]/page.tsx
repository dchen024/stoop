import type { Metadata } from "next";
import { categoryFromSlug } from "@/lib/category-path";
import { BuildingView, buildingMetadata } from "../../building-view";

// /building/:id?c=<category>, rewritten here by middleware so the filtered view can be
// cached too. Not linked directly; the visible URL keeps ?c=.
export const revalidate = 900;
export function generateStaticParams() {
  return [];
}

type Params = Promise<{ id: string; slug: string }>;

export async function generateMetadata({ params }: { params: Params }): Promise<Metadata> {
  return buildingMetadata(Number((await params).id));
}

export default async function BuildingIssuePage({ params }: { params: Params }) {
  const { id, slug } = await params;
  return <BuildingView buildingId={Number(id)} category={categoryFromSlug(slug)} />;
}
