/*
 * Storage utilities:
 * 1. Safe localStorage adapter for Zustand stores (bag, profile, orders).
 * 2. Supabase Storage client integration for product images in bucket 'product-images'.
 */
import type { StateStorage } from 'zustand/middleware';
import { getAdminSupabase, getSupabase } from './supabase';
import { getSupabaseConfig } from './supabaseConfig';

// ── 1. LocalStorage Safe Adapter ────────────────────────────────────────────
// localStorage can be missing or throw (private windows, blocked site data).
// Every read and write goes through here so the UI works without it.

export function readStored(key: string): string | null {
  try {
    return typeof window !== 'undefined' ? window.localStorage.getItem(key) : null;
  } catch {
    return null;
  }
}

export function writeStored(key: string, value: string): void {
  try {
    if (typeof window !== 'undefined') {
      window.localStorage.setItem(key, value);
    }
  } catch {
    /* storage unavailable: the value lasts for this page view only */
  }
}

export function removeStored(key: string): void {
  try {
    if (typeof window !== 'undefined') {
      window.localStorage.removeItem(key);
    }
  } catch {
    /* ignore */
  }
}

/** Zustand persist adapter that never throws. */
export const safeStorage: StateStorage = {
  getItem: readStored,
  setItem: writeStored,
  removeItem: removeStored,
};

// ── 2. Supabase Image Bucket Storage ────────────────────────────────────────
export const BUCKET_NAME = 'product-images';

export interface StorageUploadResult {
  url: string;
  path: string;
  filename: string;
}

const MAX_IMAGE_BYTES = 10 * 1024 * 1024;
const ALLOWED_IMAGE_TYPES = new Set(['image/jpeg', 'image/png', 'image/webp', 'image/avif']);

/**
 * Uploads a verified image file to `product-images` via the authenticated admin client.
 * Enforces 10 MB size and safe image MIME allowlist (excluding SVG/XSS payloads).
 * Falls back to local Data URL only when Supabase is unconfigured (offline/test runs).
 */
export async function uploadProductImage(
  file: File,
  prefix = 'perfumes',
): Promise<StorageUploadResult> {
  if (file.size > MAX_IMAGE_BYTES) {
    throw new Error('Image exceeds the 10 MB bucket upload limit.');
  }
  if (file.type && !ALLOWED_IMAGE_TYPES.has(file.type.toLowerCase())) {
    throw new Error(`Unsupported image format (${file.type}). Use PNG, JPEG, WebP, or AVIF.`);
  }

  const sanitizedName = file.name
    .toLowerCase()
    .replace(/[^a-z0-9.]/g, '-')
    .replace(/-+/g, '-');
  const path = `${prefix}/${Date.now()}-${sanitizedName}`;

  let backendConfigured = false;
  try {
    const cfg = await getSupabaseConfig();
    backendConfigured = Boolean(cfg.projectUrl && cfg.anonKey);
  } catch {
    backendConfigured = false;
  }

  if (!backendConfigured) {
    return readAsDataUrl(file, path);
  }

  const supabase = await getAdminSupabase();
  const { data, error } = await supabase.storage.from(BUCKET_NAME).upload(path, file, {
    cacheControl: '3600',
    upsert: true,
    contentType: file.type || 'image/jpeg',
  });

  if (error) {
    throw new Error(`Supabase Storage upload failed: ${error.message}`);
  }

  const { data: publicData } = supabase.storage.from(BUCKET_NAME).getPublicUrl(data.path);
  return {
    url: publicData.publicUrl,
    path: data.path,
    filename: file.name,
  };
}

/**
 * Resolves the public URL for an image stored in the product-images bucket.
 */
export async function getProductImageUrl(path: string): Promise<string> {
  if (path.startsWith('http://') || path.startsWith('https://') || path.startsWith('data:')) {
    return path;
  }
  try {
    const supabase = await getSupabase();
    const { data } = supabase.storage.from(BUCKET_NAME).getPublicUrl(path);
    return data.publicUrl;
  } catch {
    return path;
  }
}

/**
 * Fallback to read file as base64 data url when offline or testing without network.
 */
async function readAsDataUrl(file: File, fallbackPath: string): Promise<StorageUploadResult> {
  if (typeof FileReader !== 'undefined') {
    return new Promise((resolve) => {
      const reader = new FileReader();
      reader.onload = () => {
        resolve({
          url: reader.result as string,
          path: fallbackPath,
          filename: file.name,
        });
      };
      reader.onerror = () => {
        resolve({
          url: '',
          path: fallbackPath,
          filename: file.name,
        });
      };
      reader.readAsDataURL(file);
    });
  }

  // Node environment / testing fallback
  try {
    const arrayBuffer = await file.arrayBuffer();
    const nodeBuf = (globalThis as Record<string, unknown>).Buffer as
      | { from: (b: ArrayBuffer) => { toString: (enc: string) => string } }
      | undefined;
    const base64 = nodeBuf
      ? nodeBuf.from(arrayBuffer).toString('base64')
      : typeof btoa === 'function'
        ? btoa(String.fromCharCode(...new Uint8Array(arrayBuffer)))
        : '';
    return {
      url: `data:${file.type || 'image/png'};base64,${base64}`,
      path: fallbackPath,
      filename: file.name,
    };
  } catch {
    return {
      url: '',
      path: fallbackPath,
      filename: file.name,
    };
  }
}
