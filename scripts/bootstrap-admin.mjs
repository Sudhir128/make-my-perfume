#!/usr/bin/env node
/**
 * Make My Perfume — Root Admin Security Bootstrap Script
 * Seeds the designated INITIAL_ADMIN_EMAIL as active 'owner' in public.admin_users
 * AND locks claim_initial_admin() against first-visitor public takeover BEFORE launch.
 *
 * Usage:
 *   node scripts/bootstrap-admin.mjs --email=owner@makemyperfume.in
 *   (or set INITIAL_ADMIN_EMAIL in .env.local + SUPABASE_PROJECT_URL + SUPABASE_SERVICE_ROLE_KEY)
 */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');

function loadEnv() {
  const env = { ...process.env };
  for (const file of ['.env', '.env.local']) {
    const p = path.join(ROOT, file);
    if (!fs.existsSync(p)) continue;
    for (const line of fs.readFileSync(p, 'utf8').split(/\r?\n/)) {
      const m = line.match(/^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$/);
      if (m && !line.trim().startsWith('#') && !(m[1] in env)) {
        env[m[1]] = m[2].replace(/^["']|["']$/g, '');
      }
    }
  }
  return env;
}

export function validateBootstrapConfig(email, env) {
  const cleanEmail = String(email || env.INITIAL_ADMIN_EMAIL || '').trim().toLowerCase();
  if (!/^\S+@\S+\.\S+$/.test(cleanEmail)) {
    throw new Error('Provide a valid owner email via --email=... or INITIAL_ADMIN_EMAIL.');
  }
  const url = (env.SUPABASE_PROJECT_URL || '').replace(/\/+$/, '');
  const serviceKey = (env.SUPABASE_SERVICE_ROLE_KEY || '').trim();
  if (!url || !serviceKey) {
    throw new Error('SUPABASE_PROJECT_URL and SUPABASE_SERVICE_ROLE_KEY must be set in .env or .env.local.');
  }
  return { email: cleanEmail, url, serviceKey };
}

async function main() {
  const args = process.argv.slice(2);
  if (args.includes('--help') || args.includes('-h')) {
    console.log(`Usage: node scripts/bootstrap-admin.mjs [--email=owner@makemyperfume.in] [--unlock]`);
    process.exit(0);
  }
  const emailArg = args.find((a) => a.startsWith('--email='))?.slice('--email='.length);
  const lockClaim = !args.includes('--unlock');
  const env = loadEnv();
  const { email, url, serviceKey } = validateBootstrapConfig(emailArg, env);

  const res = await fetch(`${url}/rest/v1/rpc/admin_seed_owner`, {
    method: 'POST',
    headers: {
      apikey: serviceKey,
      Authorization: `Bearer ${serviceKey}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({ p_email: email, p_lock_claim: lockClaim }),
  });
  const json = await res.json().catch(() => ({}));
  if (!res.ok) {
    throw new Error(`admin_seed_owner failed (HTTP ${res.status}): ${json?.message || JSON.stringify(json)}`);
  }
  console.log(`Root owner seeded & claim lock=${lockClaim}: ${email}`);
}

const isMain = process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  main().catch((err) => {
    console.error(err instanceof Error ? err.message : String(err));
    process.exit(1);
  });
}
