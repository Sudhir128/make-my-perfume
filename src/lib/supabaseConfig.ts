export interface SupabaseRuntimeConfig {
  projectUrl: string;
  anonKey: string;
  merchantUpiId?: string;
  merchantName?: string;
  razorpayKeyId?: string;
  shiprocketEnabled?: boolean;
  whatsappEnabled?: boolean;
  initialAdminLocked?: boolean;
  sellerLegalName?: string;
  sellerGstin?: string;
  sellerAddress?: string;
  sellerStateCode?: string;
  hsnCode?: string;
  gstRatePct?: number;
}

let cachedConfig: SupabaseRuntimeConfig | null = null;
let configPromise: Promise<SupabaseRuntimeConfig> | null = null;

/**
 * Fetches Supabase credentials and optional runtime metadata dynamically via HTTP.
 *
 * This ensures that credentials are never hardcoded or visible in the
 * client-side JavaScript bundle, and do not appear in a static client env.
 */
export async function getSupabaseConfig(): Promise<SupabaseRuntimeConfig> {
  if (cachedConfig) {
    return cachedConfig;
  }

  if (!configPromise) {
    const endpoint = import.meta.env.VITE_CONFIG_ENDPOINT || '/api/config';
    configPromise = fetch(endpoint)
      .then((res) => {
        if (!res.ok) {
          throw new Error(`Failed to fetch runtime config: ${res.status} ${res.statusText}`);
        }
        return res.json() as Promise<SupabaseRuntimeConfig>;
      })
      .then((config) => {
        cachedConfig = config;
        return config;
      })
      .catch((err) => {
        configPromise = null;
        throw err;
      });
  }

  return configPromise;
}

/**
 * Returns already-loaded runtime configuration synchronously (or null if not loaded yet).
 */
export function getCachedSupabaseConfig(): SupabaseRuntimeConfig | null {
  return cachedConfig;
}

/**
 * Reset config cache (used in testing).
 */
export function resetCachedConfigForTesting(): void {
  cachedConfig = null;
  configPromise = null;
}
