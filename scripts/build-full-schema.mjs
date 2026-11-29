import fs from 'node:fs';
import path from 'node:path';

const ROOT = process.cwd();
const MIGRATIONS_DIR = path.join(ROOT, 'supabase', 'migrations');
const STAGING_DIR = path.join(ROOT, 'supabase', 'staging');
const OUTPUT_PATH = path.join(ROOT, 'supabase', 'complete-database-setup.sql');

const migrationFiles = fs.readdirSync(MIGRATIONS_DIR)
  .filter(f => f.endsWith('.sql'))
  .sort();

console.log('Found migrations:', migrationFiles);

const chunks = [
  '-- ==============================================================================',
  '-- MAKE MY PERFUME — COMPLETE DATABASE PROVISIONING SCRIPT',
  '-- Run this entire script in Supabase Dashboard -> SQL Editor -> Run',
  '-- ==============================================================================\n'
];

for (const file of migrationFiles) {
  const filePath = path.join(MIGRATIONS_DIR, file);
  chunks.push(`-- ── Migration: ${file} ───────────────────────────────────`);
  chunks.push(fs.readFileSync(filePath, 'utf8'));
  chunks.push('\n');
}

// Staged 178 perfumes catalog seed
const stockSqlPath = path.join(STAGING_DIR, 'stock-2026-11-28.sql');
if (fs.existsSync(stockSqlPath)) {
  chunks.push('-- ── Master Fragrance Catalog (178 Items & Variants) ──────────');
  chunks.push(fs.readFileSync(stockSqlPath, 'utf8'));
  chunks.push('\n');
}

// Product images seed
const stockImagesSqlPath = path.join(STAGING_DIR, 'stock-images-2026-11-28.sql');
if (fs.existsSync(stockImagesSqlPath)) {
  chunks.push('-- ── Product Images & Atelier Photography Mappings ───────────');
  chunks.push(fs.readFileSync(stockImagesSqlPath, 'utf8'));
  chunks.push('\n');
}

const fullSql = chunks.join('\n');
fs.writeFileSync(OUTPUT_PATH, fullSql, 'utf8');

console.log('Generated complete database setup SQL at:', OUTPUT_PATH);
console.log('File size:', (fullSql.length / 1024).toFixed(1), 'KB');
