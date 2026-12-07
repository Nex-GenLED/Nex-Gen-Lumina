/**
 * Product naming for server-side display text: customer and staff emails,
 * voice device metadata, and the AI persona prompts.
 *
 * Mirror of `lib/branding.dart` in the app. Keep the values in step.
 *
 * These are DISPLAY names only. Identifiers that happen to contain the old
 * name (the `lumina-main` voice device id, the `lumina_usage` collection,
 * function / export names, OAuth client ids and redirect URIs, the bridge's
 * `Lumina-XXXX` device name) are deliberately NOT derived from these
 * constants and must not be renamed.
 *
 * Plain-JS entry points that cannot import this module (functions/index.js,
 * alexa-skill/, google-home/) declare the same constants at the top of the
 * file. Change them together.
 */

/** Full product name. Use on the first reference in an email or page. */
export const PRODUCT_NAME = "Nex-Gen Beyond";

/** Short product name. Fine for later references on the same surface. */
export const PRODUCT_SHORT_NAME = "Beyond";

/** The in-app assistant's name (persona prompts). */
export const ASSISTANT_NAME = "Beyond AI";

/**
 * The product's previous name. Only for alias matching and "previously
 * called" copy; never show it as the current name.
 */
export const LEGACY_PRODUCT_NAME = "Lumina";
