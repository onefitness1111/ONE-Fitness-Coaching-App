import { describe, expect, it } from "vitest";
import {
  APP_STORE_URL,
  GOOGLE_PLAY_URL,
  getDownloadOptions,
} from "../src/storeLinks.js";

describe("download store options", () => {
  it("keeps one App Store URL constant", () => {
    expect(APP_STORE_URL).toBe("https://apps.apple.com/app/id6811959585");
  });

  it("lists App Store and hides Google Play while its URL is empty", () => {
    expect(GOOGLE_PLAY_URL).toBe("");
    expect(getDownloadOptions()).toEqual([
      {
        id: "app-store",
        store: "app-store",
        label: "App Store",
        href: APP_STORE_URL,
      },
    ]);
  });

  it("adds Google Play when a URL is set", () => {
    expect(
      getDownloadOptions({
        googlePlayUrl: "https://play.google.com/store/apps/details?id=com.onefitness",
      }),
    ).toEqual([
      {
        id: "app-store",
        store: "app-store",
        label: "App Store",
        href: APP_STORE_URL,
      },
      {
        id: "google-play",
        store: "google-play",
        label: "Google Play",
        href: "https://play.google.com/store/apps/details?id=com.onefitness",
      },
    ]);
  });
});
