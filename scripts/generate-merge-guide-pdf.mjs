import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { chromium } from 'playwright';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const rootDir = path.resolve(__dirname, '..');

async function renderPdf() {
  const htmlPath = path.join(rootDir, 'docs', 'codebase-merge-guide.html');
  const pdfPath = path.join(rootDir, 'docs', 'Make_My_Perfume_Codebase_Merge_Guide.pdf');

  console.log(`Reading HTML template from: ${htmlPath}`);
  const htmlContent = fs.readFileSync(htmlPath, 'utf-8');

  const chromePath = 'C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe';
  const edgePath = 'C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe';
  const exePath = fs.existsSync(chromePath) ? chromePath : (fs.existsSync(edgePath) ? edgePath : undefined);

  console.log(`Launching browser using executable: ${exePath}`);
  const browser = await chromium.launch({
    executablePath: exePath,
    headless: true,
  });

  const page = await browser.newPage();
  await page.setContent(htmlContent, { waitUntil: 'networkidle' });

  // Wait a moment for web fonts to settle
  await page.evaluate(() => document.fonts.ready);

  console.log(`Rendering PDF to: ${pdfPath}`);
  await page.pdf({
    path: pdfPath,
    format: 'A4',
    printBackground: true,
    preferCSSPageSize: true,
    margin: {
      top: '12mm',
      bottom: '12mm',
      left: '12mm',
      right: '12mm',
    },
  });

  await browser.close();

  const stats = fs.statSync(pdfPath);
  console.log(`PDF successfully generated! Size: ${(stats.size / 1024).toFixed(2)} KB (${stats.size} bytes)`);
}

renderPdf().catch((err) => {
  console.error('Failed to generate PDF:', err);
  process.exit(1);
});
