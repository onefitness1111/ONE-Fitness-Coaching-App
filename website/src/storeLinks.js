/** Single source of truth for the iOS App Store listing. */
export const APP_STORE_URL = "https://apps.apple.com/app/id6811959585";

/**
 * Set this to the Play Store listing when the Android app is live.
 * The Download dialog hides Google Play while this stays empty.
 */
export const GOOGLE_PLAY_URL = "";

export function getDownloadOptions({
  appStoreUrl = APP_STORE_URL,
  googlePlayUrl = GOOGLE_PLAY_URL,
} = {}) {
  return [
    appStoreUrl
      ? {
          id: "app-store",
          store: "app-store",
          label: "App Store",
          href: appStoreUrl,
        }
      : null,
    googlePlayUrl
      ? {
          id: "google-play",
          store: "google-play",
          label: "Google Play",
          href: googlePlayUrl,
        }
      : null,
  ].filter(Boolean);
}
