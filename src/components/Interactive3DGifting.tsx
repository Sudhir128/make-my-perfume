import { useEffect, useRef, useState } from 'react';
import * as THREE from 'three';
import { RoundedBoxGeometry } from 'three/addons/geometries/RoundedBoxGeometry.js';
import { Gift, Rotate3d, Sparkles, Check } from 'lucide-react';
import type { Product } from '../data/catalog';
import { useBag } from '../store/bag';
import { useToast } from '../store/toast';
import styles from './Interactive3DGifting.module.css';

interface Interactive3DGiftingProps {
  products: Product[];
}

type PackagingType = 'linen' | 'obsidian' | 'gold';

const PACKAGING_CONFIG: Record<PackagingType, { name: string; color: number; roughness: number; metalness: number; swatch: string }> = {
  linen: {
    name: 'Atelier Ivory Linen',
    color: 0xf5f1e8,
    roughness: 0.88,
    metalness: 0.05,
    swatch: '#F5F1E8',
  },
  obsidian: {
    name: 'Midnight Obsidian',
    color: 0x1c1b1f,
    roughness: 0.92,
    metalness: 0.15,
    swatch: '#1C1B1F',
  },
  gold: {
    name: 'Imperial Gold Leaf',
    color: 0xc8a96e,
    roughness: 0.32,
    metalness: 0.78,
    swatch: '#C8A96E',
  },
};

const SUGGESTED_INSCRIPTIONS = [
  'For My Love',
  'Bespoke No. 1',
  'Forever Yours',
  'Happy Anniversary',
  'To Someone Special',
];

export function Interactive3DGifting({ products }: Interactive3DGiftingProps) {
  const mountRef = useRef<HTMLDivElement>(null);
  const addProduct = useBag((s) => s.addProduct);
  const showToast = useToast((s) => s.show);

  // Form states
  const [inscription, setInscription] = useState('For Someone Special');
  const [packaging, setPackaging] = useState<PackagingType>('linen');
  const [selectedSlug, setSelectedSlug] = useState(products[0]?.slug ?? 'inspired-by-creed-aventus');
  const withRibbon = true;

  const selectedProduct = products.find((p) => p.slug === selectedSlug) ?? products[0];

  // Three.js refs for real-time mutation
  const labelTextureRef = useRef<THREE.CanvasTexture | null>(null);
  const boxMeshRef = useRef<THREE.Mesh | null>(null);
  const ribbonGroupRef = useRef<THREE.Group | null>(null);

  // Redraw the 2D label canvas and update texture
  const updateLabelCanvas = (text: string, prodName: string) => {
    const canvas = document.createElement('canvas');
    canvas.width = 1024;
    canvas.height = 1024;
    const ctx = canvas.getContext('2d');
    if (!ctx) return null;

    // Background paper
    ctx.fillStyle = '#FAF7F2';
    ctx.fillRect(0, 0, 1024, 1024);

    // Double Gold Border
    ctx.strokeStyle = '#C5A96E';
    ctx.lineWidth = 14;
    ctx.strokeRect(40, 40, 944, 944);

    ctx.strokeStyle = '#D4AF37';
    ctx.lineWidth = 4;
    ctx.strokeRect(64, 64, 896, 896);

    // Atelier Header
    ctx.textAlign = 'center';
    ctx.fillStyle = '#7A5A22';
    ctx.font = '600 38px "Jost", sans-serif';
    ctx.letterSpacing = '8px';
    ctx.fillText('MAKE MY PERFUME', 512, 160);

    ctx.fillStyle = '#8C827A';
    ctx.font = '400 28px "Jost", sans-serif';
    ctx.letterSpacing = '6px';
    ctx.fillText('ATELIER EXTRAIT DE PARFUM', 512, 220);

    // Divider Line
    ctx.strokeStyle = '#E2D8C3';
    ctx.lineWidth = 3;
    ctx.beginPath();
    ctx.moveTo(220, 260);
    ctx.lineTo(804, 260);
    ctx.stroke();

    // Fragrance Title
    ctx.fillStyle = '#1C1B1F';
    ctx.font = '600 56px "Cormorant Garamond", serif';
    const displayTitle = prodName || 'Signature Edition';
    // Truncate cleanly if too long
    const cleanTitle = displayTitle.length > 28 ? displayTitle.slice(0, 26) + '...' : displayTitle;
    ctx.fillText(cleanTitle, 512, 380);

    // Custom Inscription Banner
    ctx.fillStyle = '#F0EBE1';
    ctx.fillRect(100, 470, 824, 220);
    ctx.strokeStyle = '#C5A96E';
    ctx.lineWidth = 2;
    ctx.strokeRect(100, 470, 824, 220);

    ctx.fillStyle = '#7A5A22';
    ctx.font = '500 24px "Jost", sans-serif';
    ctx.letterSpacing = '4px';
    ctx.fillText('PERSONAL FLACON INSCRIPTION', 512, 520);

    ctx.fillStyle = '#1C1B1F';
    ctx.font = 'italic 600 58px "Cormorant Garamond", serif';
    const cleanInscription = text.trim() ? `"${text.trim()}"` : '"Bespoke Edition"';
    ctx.fillText(cleanInscription, 512, 615);

    // Footer Volume / Batch
    ctx.fillStyle = '#8C827A';
    ctx.font = '400 30px "Jost", sans-serif';
    ctx.letterSpacing = '5px';
    ctx.fillText('100 ML · 3.4 FL. OZ. · CHENNAI ATELIER', 512, 830);

    ctx.fillStyle = '#B3A89B';
    ctx.font = '400 22px "Jost", sans-serif';
    ctx.fillText('HAND-COMPOUNDED & BESPOKE GIFT BOX', 512, 880);

    return canvas;
  };

  // Update 3D label texture when inscription or product changes
  useEffect(() => {
    if (!labelTextureRef.current) return;
    const canvas = updateLabelCanvas(inscription, selectedProduct?.name ?? '');
    if (canvas) {
      labelTextureRef.current.image = canvas;
      labelTextureRef.current.needsUpdate = true;
    }
  }, [inscription, selectedProduct]);

  // Update box material when packaging changes
  useEffect(() => {
    if (!boxMeshRef.current) return;
    const cfg = PACKAGING_CONFIG[packaging];
    const mat = boxMeshRef.current.material as THREE.MeshStandardMaterial;
    if (mat) {
      mat.color.setHex(cfg.color);
      mat.roughness = cfg.roughness;
      mat.metalness = cfg.metalness;
      mat.needsUpdate = true;
    }
  }, [packaging]);

  // Update ribbon visibility
  useEffect(() => {
    if (ribbonGroupRef.current) {
      ribbonGroupRef.current.visible = withRibbon;
    }
  }, [withRibbon]);

  // Setup Three.js WebGL scene
  useEffect(() => {
    const container = mountRef.current;
    if (!container) return;

    let width = container.clientWidth || 500;
    let height = container.clientHeight || 540;

    // Scene & Camera
    const scene = new THREE.Scene();
    const camera = new THREE.PerspectiveCamera(35, width / height, 0.1, 100);
    camera.position.set(0, 0.35, 5.2);

    // Renderer
    const renderer = new THREE.WebGLRenderer({ alpha: true, antialias: true, powerPreference: 'high-performance' });
    renderer.setSize(width, height);
    renderer.setPixelRatio(Math.min(window.devicePixelRatio, 2));
    renderer.toneMapping = THREE.ACESFilmicToneMapping;
    renderer.toneMappingExposure = 1.15;
    container.appendChild(renderer.domElement);

    // Lighting
    const ambientLight = new THREE.AmbientLight(0xfff9f0, 1.4);
    scene.add(ambientLight);

    const keyLight = new THREE.DirectionalLight(0xffeedd, 2.4);
    keyLight.position.set(3.5, 4.5, 4.0);
    scene.add(keyLight);

    const rimLight = new THREE.DirectionalLight(0xd4af37, 1.6);
    rimLight.position.set(-3.5, 2.5, -3.0);
    scene.add(rimLight);

    const softFill = new THREE.PointLight(0xd4a359, 1.0, 10);
    softFill.position.set(0, -0.8, 2.2);
    scene.add(softFill);

    // Root Group for interactive rotation
    const modelGroup = new THREE.Group();
    scene.add(modelGroup);

    // ── 1. Luxury Perfume Bottle ─────────────────────────────────────
    const bottleGroup = new THREE.Group();

    // Outer Glass Body (Solid luxury weight)
    const glassGeo = new THREE.CylinderGeometry(0.66, 0.66, 1.85, 48);
    const glassMat = new THREE.MeshPhysicalMaterial({
      color: 0xffffff,
      transmission: 0.94,
      opacity: 1,
      transparent: true,
      roughness: 0.04,
      ior: 1.52,
      thickness: 0.8,
      specularIntensity: 1.0,
      clearcoat: 1.0,
      clearcoatRoughness: 0.05,
    });
    const glassMesh = new THREE.Mesh(glassGeo, glassMat);
    bottleGroup.add(glassMesh);

    // Perfume Liquid (Warm golden amber)
    const liquidGeo = new THREE.CylinderGeometry(0.58, 0.58, 1.4, 36);
    const liquidMat = new THREE.MeshPhysicalMaterial({
      color: 0xd4a359,
      transmission: 0.65,
      opacity: 0.9,
      transparent: true,
      roughness: 0.1,
      ior: 1.34,
    });
    const liquidMesh = new THREE.Mesh(liquidGeo, liquidMat);
    liquidMesh.position.y = -0.15;
    bottleGroup.add(liquidMesh);

    // Gold Dip Tube
    const tubeGeo = new THREE.CylinderGeometry(0.015, 0.015, 1.5, 16);
    const tubeMat = new THREE.MeshStandardMaterial({ color: 0xd4af37, metalness: 0.85, roughness: 0.2 });
    const tubeMesh = new THREE.Mesh(tubeGeo, tubeMat);
    tubeMesh.position.y = -0.12;
    bottleGroup.add(tubeMesh);

    // Gold Shoulder / Spray Collar
    const collarGeo = new THREE.CylinderGeometry(0.24, 0.66, 0.22, 40);
    const goldMat = new THREE.MeshStandardMaterial({
      color: 0xd4af37,
      metalness: 0.85,
      roughness: 0.25,
    });
    const collarMesh = new THREE.Mesh(collarGeo, goldMat);
    collarMesh.position.y = 1.0;
    bottleGroup.add(collarMesh);

    // Gold Knurled Cap
    const capGeo = new THREE.CylinderGeometry(0.32, 0.32, 0.62, 36);
    const capMesh = new THREE.Mesh(capGeo, goldMat);
    capMesh.position.y = 1.38;
    bottleGroup.add(capMesh);

    // ── 2. Real-time Inscribed 3D Label ──────────────────────────────
    const initialCanvas = updateLabelCanvas(inscription, selectedProduct?.name ?? '');
    const labelTexture = new THREE.CanvasTexture(initialCanvas!);
    labelTexture.generateMipmaps = true;
    labelTextureRef.current = labelTexture;

    const labelGeo = new THREE.CylinderGeometry(0.665, 0.665, 0.95, 36, 1, true, -Math.PI / 3.4, Math.PI / 1.7);
    const labelMat = new THREE.MeshBasicMaterial({
      map: labelTexture,
      transparent: true,
      side: THREE.FrontSide,
    });
    const labelMesh = new THREE.Mesh(labelGeo, labelMat);
    labelMesh.position.y = -0.05;
    bottleGroup.add(labelMesh);

    modelGroup.add(bottleGroup);

    // ── 3. Luxury Coffret Gift Box Base ───────────────────────────────
    const cfg = PACKAGING_CONFIG[packaging];
    const boxGeo = new RoundedBoxGeometry(2.35, 0.42, 1.85, 4, 0.08);
    const boxMat = new THREE.MeshStandardMaterial({
      color: cfg.color,
      roughness: cfg.roughness,
      metalness: cfg.metalness,
    });
    const boxMesh = new THREE.Mesh(boxGeo, boxMat);
    boxMesh.position.set(0, -1.15, -0.15);
    boxMeshRef.current = boxMesh;
    modelGroup.add(boxMesh);

    // Velvet Cushion Interior
    const cushionGeo = new RoundedBoxGeometry(2.15, 0.22, 1.65, 3, 0.05);
    const cushionMat = new THREE.MeshStandardMaterial({
      color: 0x1f1d1b,
      roughness: 0.96,
      metalness: 0.05,
    });
    const cushionMesh = new THREE.Mesh(cushionGeo, cushionMat);
    cushionMesh.position.set(0, -0.98, -0.15);
    modelGroup.add(cushionMesh);

    // ── 4. Silk Gift Ribbon & Wax Seal ────────────────────────────────
    const ribbonGroup = new THREE.Group();
    const ribbonMat = new THREE.MeshStandardMaterial({ color: 0x8b1e2a, roughness: 0.4, metalness: 0.2 });

    const ribbonHGeo = new THREE.BoxGeometry(2.4, 0.04, 0.25);
    const ribbonH = new THREE.Mesh(ribbonHGeo, ribbonMat);
    ribbonH.position.set(0, -0.93, 0.4);
    ribbonGroup.add(ribbonH);

    // Gold Wax Seal Emblem
    const sealGeo = new THREE.CylinderGeometry(0.18, 0.18, 0.05, 24);
    const sealMat = new THREE.MeshStandardMaterial({ color: 0xd4af37, roughness: 0.3, metalness: 0.85 });
    const sealMesh = new THREE.Mesh(sealGeo, sealMat);
    sealMesh.rotation.x = Math.PI / 2;
    sealMesh.position.set(0, -0.92, 0.55);
    ribbonGroup.add(sealMesh);

    ribbonGroupRef.current = ribbonGroup;
    modelGroup.add(ribbonGroup);

    // ── 5. Interactive Drag & Momentum Orbit ──────────────────────────
    let isDragging = false;
    let prevPointerX = 0;
    let prevPointerY = 0;
    let targetRotationY = 0;
    let targetRotationX = 0.08;
    let currentRotationY = 0;
    let currentRotationX = 0.08;

    const onPointerDown = (e: PointerEvent) => {
      isDragging = true;
      prevPointerX = e.clientX;
      prevPointerY = e.clientY;
    };

    const onPointerMove = (e: PointerEvent) => {
      if (!isDragging) return;
      const deltaX = e.clientX - prevPointerX;
      const deltaY = e.clientY - prevPointerY;
      prevPointerX = e.clientX;
      prevPointerY = e.clientY;

      targetRotationY += deltaX * 0.008;
      targetRotationX += deltaY * 0.005;
      // Clamp pitch so bottle doesn't flip
      targetRotationX = Math.max(-0.25, Math.min(0.35, targetRotationX));
    };

    const onPointerUp = () => {
      isDragging = false;
    };

    container.addEventListener('pointerdown', onPointerDown);
    window.addEventListener('pointermove', onPointerMove);
    window.addEventListener('pointerup', onPointerUp);

    // Animation Loop
    let animId: number;
    const animate = () => {
      animId = requestAnimationFrame(animate);

      // Gentle idle spin when not dragging
      if (!isDragging) {
        targetRotationY += 0.002;
      }

      // Smooth damping interpolation
      currentRotationY += (targetRotationY - currentRotationY) * 0.08;
      currentRotationX += (targetRotationX - currentRotationX) * 0.08;

      modelGroup.rotation.y = currentRotationY;
      modelGroup.rotation.x = currentRotationX;

      renderer.render(scene, camera);
    };
    animate();

    // Resize handler
    const onResize = () => {
      if (!container) return;
      width = container.clientWidth;
      height = container.clientHeight;
      camera.aspect = width / height;
      camera.updateProjectionMatrix();
      renderer.setSize(width, height);
    };
    window.addEventListener('resize', onResize);

    return () => {
      cancelAnimationFrame(animId);
      window.removeEventListener('resize', onResize);
      container.removeEventListener('pointerdown', onPointerDown);
      window.removeEventListener('pointermove', onPointerMove);
      window.removeEventListener('pointerup', onPointerUp);
      renderer.dispose();
      glassGeo.dispose();
      glassMat.dispose();
      boxGeo.dispose();
      boxMat.dispose();
      if (container.contains(renderer.domElement)) {
        container.removeChild(renderer.domElement);
      }
    };
  }, []);

  const handleAddToBag = () => {
    if (!selectedProduct) return;
    const customText = `[${PACKAGING_CONFIG[packaging].name}] ${inscription.trim() || 'Bespoke Edition'}`;
    addProduct(selectedProduct, 1, customText);

    showToast(`Added bespoke gift flacon with "${inscription.trim() || 'Bespoke'}" inscription to bag.`, {
      label: 'View bag',
      to: '/bag',
    });
  };

  return (
    <section id="gifting" className={styles.giftingSection} aria-labelledby="gifting-title">
      <div className={`${styles.giftingInner} page-width`}>
        {/* ── Left: Interactive 3D Flacon Stage ── */}
        <div ref={mountRef} className={styles.stageWrap} aria-label="Interactive 3D Gift Flacon with custom inscription">
          <div className={styles.stageOverlay}>
            <span className={styles.badge3D}>
              <Sparkles size={14} /> 3D Atelier Stage
            </span>
            <span className={styles.badge3D}>
              <Rotate3d size={14} /> 360° Drag to inspect
            </span>
          </div>
          <span className={styles.dragHint}>Drag in any direction to rotate flacon</span>
        </div>

        {/* ── Right: Customizer Panel ── */}
        <div className={styles.panel}>
          <div className={styles.header}>
            <p className={styles.eyebrow}>
              <Gift size={14} /> The Atelier Gifting Studio
            </p>
            <h2 id="gifting-title" className={styles.title}>
              A flacon made for them. <em>Inscribed forever.</em>
            </h2>
            <p className={styles.lede}>
              Select bespoke coffret packaging, choose their favorite signature composition, and preview their personalized dedication in real-time 3D.
            </p>
          </div>

          {/* Fragrance Selector */}
          <div className={styles.field}>
            <label htmlFor="gift-fragrance" className={styles.label}>
              <span>Select Signature Fragrance</span>
            </label>
            <select
              id="gift-fragrance"
              className={styles.select}
              value={selectedSlug}
              onChange={(e) => setSelectedSlug(e.target.value)}
            >
              {products.slice(0, 30).map((p) => (
                <option key={p.slug} value={p.slug}>
                  {p.name} ({p.collection || 'Eau de Parfum'})
                </option>
              ))}
            </select>
          </div>

          {/* Inscription Input */}
          <div className={styles.field}>
            <label htmlFor="gift-inscription" className={styles.label}>
              <span>Live 3D Flacon Inscription</span>
              <span className={styles.charCount}>{inscription.length} / 24</span>
            </label>
            <input
              id="gift-inscription"
              type="text"
              maxLength={24}
              className={styles.input}
              placeholder="e.g. For Jambun · Forever"
              value={inscription}
              onChange={(e) => setInscription(e.target.value)}
            />
            <div className={styles.chipRow}>
              {SUGGESTED_INSCRIPTIONS.map((text) => (
                <button
                  key={text}
                  type="button"
                  className={styles.chip}
                  onClick={() => setInscription(text)}
                >
                  {text}
                </button>
              ))}
            </div>
          </div>

          {/* Packaging Swatches */}
          <div className={styles.field}>
            <span className={styles.label}>Select Gift Coffret Box</span>
            <div className={styles.swatchGrid}>
              {(['linen', 'obsidian', 'gold'] as PackagingType[]).map((type) => {
                const cfg = PACKAGING_CONFIG[type];
                const active = packaging === type;
                return (
                  <button
                    key={type}
                    type="button"
                    className={[styles.swatchBtn, active ? styles.active : ''].join(' ')}
                    onClick={() => setPackaging(type)}
                    aria-pressed={active}
                  >
                    <span className={styles.swatchColor} style={{ backgroundColor: cfg.swatch }} />
                    <span className={styles.swatchName}>{cfg.name}</span>
                  </button>
                );
              })}
            </div>
          </div>

          {/* Included Luxury Touches */}
          <div className={styles.touches}>
            <span className={styles.touchItem}>
              <Check size={14} className={styles.touchIcon} /> Hand-poured 100 ml Extrait
            </span>
            <span className={styles.touchItem}>
              <Check size={14} className={styles.touchIcon} /> Velvet presentation bed
            </span>
            <span className={styles.touchItem}>
              <Check size={14} className={styles.touchIcon} /> Silk ribbon & wax seal
            </span>
            <span className={styles.touchItem}>
              <Check size={14} className={styles.touchIcon} /> Calligraphy gift note
            </span>
          </div>

          {/* Bottom CTA */}
          <div className={styles.footerAction}>
            <div className={styles.priceBlock}>
              <span className={styles.priceLabel}>All-inclusive Bespoke Gift</span>
              <span className={styles.priceValue}>₹1,429</span>
            </div>
            <button type="button" className={styles.orderBtn} onClick={handleAddToBag}>
              <Gift size={16} /> Order Bespoke Gift Flacon
            </button>
          </div>
        </div>
      </div>
    </section>
  );
}
