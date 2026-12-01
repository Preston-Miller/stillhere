"use client";

import { Analytics } from "@vercel/analytics/next";

/**
 * Vercel Web Analytics (no cookies). Query strings are dropped except utm_* tags, so ad attribution
 * survives but purchase IDs never get recorded. /download keeps nothing at all.
 */
export function SiteAnalytics() {
  return (
    <Analytics
      beforeSend={(event) => {
        const url = new URL(event.url);
        if (url.pathname === "/ads-purchase") return null; // the hidden frame on /download, not a visit
        const keep = new URLSearchParams();
        if (url.pathname !== "/download") {
          for (const [k, v] of url.searchParams) if (k.startsWith("utm_")) keep.set(k, v);
        }
        url.search = keep.toString();
        return { ...event, url: url.toString() };
      }}
    />
  );
}
