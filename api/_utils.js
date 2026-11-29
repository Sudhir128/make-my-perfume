/**
 * Shared serverless utilities (prefixed `_` so Vercel does not deploy as a public HTTP route).
 */
import crypto from 'node:crypto';

export const DEFAULT_MAX_BODY_BYTES = 256 * 1024;
export const DEFAULT_TIMEOUT_MS = 6000;

export function fetchWithTimeout(url, options = {}, timeoutMs = DEFAULT_TIMEOUT_MS, fetchImpl = fetch) {
  const signal = options.signal || (typeof AbortSignal?.timeout === 'function' ? AbortSignal.timeout(timeoutMs) : undefined);
  return fetchImpl(url, { ...options, ...(signal ? { signal } : {}) });
}

export function readRawBodyWithLimit(req, maxBytes = DEFAULT_MAX_BODY_BYTES) {
  if (typeof req?.body === 'string') {
    const buf = Buffer.from(req.body, 'utf8');
    if (buf.byteLength > maxBytes) return Promise.reject(new Error('Request payload exceeds maximum allowed size.'));
    return Promise.resolve(buf);
  }
  if (Buffer.isBuffer(req?.body)) {
    if (req.body.byteLength > maxBytes) return Promise.reject(new Error('Request payload exceeds maximum allowed size.'));
    return Promise.resolve(req.body);
  }
  if (req?.body && typeof req.body === 'object') {
    return Promise.reject(new Error('Raw request stream unavailable: body was pre-parsed.'));
  }
  return new Promise((resolve, reject) => {
    const chunks = [];
    let total = 0;
    let settled = false;
    req.on('data', (chunk) => {
      if (settled) return;
      const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
      total += buf.byteLength;
      if (total > maxBytes) {
        settled = true;
        reject(new Error('Request payload exceeds maximum allowed size.'));
        return;
      }
      chunks.push(buf);
    });
    req.on('end', () => {
      if (!settled) {
        settled = true;
        resolve(Buffer.concat(chunks));
      }
    });
    req.on('error', (err) => {
      if (!settled) {
        settled = true;
        reject(err);
      }
    });
  });
}

export async function parseJsonBody(req, maxBytes = DEFAULT_MAX_BODY_BYTES) {
  if (req?.body && typeof req.body === 'object' && !Buffer.isBuffer(req.body)) {
    return req.body;
  }
  const buf = await readRawBodyWithLimit(req, maxBytes);
  if (!buf.byteLength) return {};
  return JSON.parse(buf.toString('utf8'));
}

export function timingSafeEqualText(a, b) {
  if (typeof a !== 'string' || typeof b !== 'string') return false;
  const bufA = Buffer.from(a, 'utf8');
  const bufB = Buffer.from(b, 'utf8');
  if (bufA.byteLength !== bufB.byteLength) return false;
  return crypto.timingSafeEqual(bufA, bufB);
}

/**
 * Verifies caller Supabase Auth JWT and optional admin status against `admin_users`.
 */
export async function verifySupabaseCaller(authHeader, env = process.env, fetchImpl = fetch) {
  const supabaseUrl = (env.SUPABASE_PROJECT_URL || '').replace(/\/+$/, '');
  const anonKey = (env.SUPABASE_ANON_KEY || '').trim();
  const serviceKey = (env.SUPABASE_SERVICE_ROLE_KEY || '').trim();
  const configured = Boolean(supabaseUrl && serviceKey);

  const token =
    typeof authHeader === 'string' && authHeader.startsWith('Bearer ')
      ? authHeader.slice(7).trim()
      : '';

  if (!configured) {
    return { configured: false, authenticated: false, isAdmin: false, isServiceRole: false, userId: null, email: null };
  }

  if (token && timingSafeEqualText(token, serviceKey)) {
    return { configured: true, authenticated: true, isAdmin: true, isServiceRole: true, userId: null, email: 'service_role' };
  }

  if (!token) {
    return { configured: true, authenticated: false, isAdmin: false, isServiceRole: false, userId: null, email: null };
  }

  const res = await fetchWithTimeout(
    `${supabaseUrl}/auth/v1/user`,
    {
      headers: {
        apikey: anonKey || serviceKey,
        Authorization: `Bearer ${token}`,
      },
    },
    DEFAULT_TIMEOUT_MS,
    fetchImpl,
  );
  if (!res.ok) {
    return { configured: true, authenticated: false, isAdmin: false, isServiceRole: false, userId: null, email: null };
  }
  const user = await res.json().catch(() => null);
  if (!user?.id) {
    return { configured: true, authenticated: false, isAdmin: false, isServiceRole: false, userId: null, email: null };
  }

  let isAdmin = false;
  const email = typeof user.email === 'string' ? user.email.toLowerCase().trim() : '';
  if (email) {
    const adminRes = await fetchWithTimeout(
      `${supabaseUrl}/rest/v1/admin_users?email=eq.${encodeURIComponent(email)}&is_active=eq.true&select=id`,
      {
        headers: {
          apikey: serviceKey,
          Authorization: `Bearer ${serviceKey}`,
        },
      },
      DEFAULT_TIMEOUT_MS,
      fetchImpl,
    ).catch(() => null);
    if (adminRes?.ok) {
      const rows = await adminRes.json().catch(() => []);
      isAdmin = Array.isArray(rows) && rows.length > 0;
    }
  }

  return {
    configured: true,
    authenticated: true,
    isAdmin,
    isServiceRole: false,
    userId: String(user.id),
    email,
  };
}
