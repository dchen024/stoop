"use client";

// Shown inside the normal layout when a page fails to load its data and has no cached copy.
import * as Sentry from "@sentry/nextjs";
import { useEffect } from "react";

export default function PageError({ error }: { error: Error & { digest?: string } }) {
  useEffect(() => {
    Sentry.captureException(error);
  }, [error]);

  return (
    <div className="space-y-3">
      <h1 className="text-2xl font-bold tracking-tight">We couldn&apos;t load this page</h1>
      <p className="text-stone-600 dark:text-stone-400">
        The data for this page didn&apos;t load. This is a problem on our side and it has been reported. Please try again in a minute.
      </p>
      <button
        onClick={() => window.location.reload()}
        className="rounded-lg bg-orange-700 px-4 py-2 text-sm font-medium text-white hover:bg-orange-800"
      >
        Try again
      </button>
    </div>
  );
}
