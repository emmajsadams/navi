import type { MetadataRoute } from "next";
import { BRAND } from "../lib/brand";
export default function manifest(): MetadataRoute.Manifest {
  return {
    id: "/",
    name: BRAND,
    short_name: BRAND,
    description: "Tasks, notes and calendar, shared with your AI tools.",
    start_url: "/",
    scope: "/",
    display: "standalone",
    background_color: "#f2f3ef",
    theme_color: "#f2f3ef",
    icons: [
      {
        src: "/icons/navi-192.png",
        sizes: "192x192",
        type: "image/png",
        purpose: "any",
      },
      {
        src: "/icons/navi-512.png",
        sizes: "512x512",
        type: "image/png",
        purpose: "any",
      },
      {
        src: "/icons/navi-maskable-512.png",
        sizes: "512x512",
        type: "image/png",
        purpose: "maskable",
      },
    ],
  };
}
