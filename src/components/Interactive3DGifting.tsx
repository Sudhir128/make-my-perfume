import { useEffect, useRef, useState } from 'react';
import * as THREE from 'three';
import { RoundedBoxGeometry } from 'three/addons/geometries/RoundedBoxGeometry.js';
import { RoomEnvironment } from 'three/addons/environments/RoomEnvironment.js';
import { Gift, Rotate3d, Sparkles, Check } from 'lucide-react';
import type { Product } from '../data/catalog';
import { useBag } from '../store/bag';
import { useToast } from '../store/toast';
import styles from './Interactive3DGifting.module.css';

interface Interactive3DGiftingProps {
  products: Product[];
}

type PackagingType = 'linen' | 'obsidian' | 'gold';

interface PackagingStyle {
  name: string;
  color: number;
  roughness: number;
  metalness: number;
  swatch: string;
}

const PACKAGING_CONFIG: Record<PackagingType, PackagingStyle> = {
  linen: {
    name: 'Atelier Ivory Linen',
    color: 0xede7db,
    roughness: 0.82,
    metalness: 0.02,
    swatch: '#EDE7DB',
  },
  obsidian: {
    name: 'Midnight Obsidian',
    color: 0x141315,
    roughness: 0.88,
    metalness: 0.05,
    swatch: '#141315',
  },
  gold: {
    name: 'Imperial Gold Leaf',
    color: 0xc5a566,
    roughness: 0.28,
    metalness: 0.82,
    swatch: '#C5A566',
  },
};

const SUGGESTED_INSCRIPTIONS = [
  'For My Love',
  'Bespoke No. 1',
  'Forever Yours',
  'Happy Anniversary',
  'To Someone Special',
];

/** Procedural linen paper weave texture for tactile luxury box realism */
function createLinenPaperTexture(baseHex: string): THREE.CanvasTexture | null {
  const canvas = document.createElement('canvas');
  canvas.width = 512;
  canvas.height = 512;
  const ctx = canvas.getContext('2d');
  if (!ctx) return null;

  ctx.fillStyle = baseHex;
  ctx.fillRect(0, 0, 512, 512);

  // Subtle linen weave cross-hatching
  ctx.fillStyle = 'rgba(20, 15, 10, 0.04)';
  for (let i = 0; i < 512; i += 4) {
    ctx.fillRect(i, 0, 1.2, 512);
    ctx.fillRect(0, i, 512, 1.2);
  }
  ctx.fillStyle = 'rgba(255, 255, 255, 0.06)';
  for (let i = 2; i < 512; i += 4) {
    ctx.fillRect(i, 0, 1, 512);
    ctx.fillRect(0, i, 512, 1);
  }

  const tex = new THREE.CanvasTexture(canvas);
  tex.wrapS = THREE.RepeatWrapping;
  tex.wrapT = THREE.RepeatWrapping;
  tex.repeat.set(2, 2);
  tex.generateMipmaps = true;
  return tex;
}

/** Procedural radial shadow for soft realistic contact grounding */
function createShadowTexture(): THREE.CanvasTexture | null {
  const canvas = document.createElement('canvas');
  canvas.width = 512;
  canvas.height = 512;
  const ctx = canvas.getContext('2d');
  if (!ctx) return null;

  const gradient = ctx.createRadialGradient(256, 256, 30, 256, 256, 240);
  gradient.addColorStop(0, 'rgba(15, 12, 10, 0.48)');
  gradient.addColorStop(0.35, 'rgba(15, 12, 10, 0.28)');
  gradient.addColorStop(0.7, 'rgba(15, 12, 10, 0.08)');
  gradient.addColorStop(1, 'rgba(15, 12, 10, 0)');
  ctx.fillStyle = gradient;
  ctx.fillRect(0, 0, 512, 512);

  const tex = new THREE.CanvasTexture(canvas);
  tex.generateMipmaps = true;
  return tex;
}

/** Procedural embossed gold atelier plaque for the front face of the coffret box */
function createBoxPlaqueTexture(): THREE.CanvasTexture | null {
  const canvas = document.createElement('canvas');
  canvas.width = 1024;
  canvas.height = 256;
  const ctx = canvas.getContext('2d');
  if (!ctx) return null;

  // Rich metallic gradient
  const grad = ctx.createLinearGradient(0, 0, 1024, 0);
  grad.addColorStop(0, '#C29B46');
  grad.addColorStop(0.25, '#F5DE9B');
  grad.addColorStop(0.5, '#E5C06E');
  grad.addColorStop(0.75, '#F9E5AF');
  grad.addColorStop(1, '#B58838');
  ctx.fillStyle = grad;
  ctx.fillRect(0, 0, 1024, 256);

  // Fine bevel border
  ctx.strokeStyle = '#5E4314';
  ctx.lineWidth = 6;
  ctx.strokeRect(12, 12, 1000, 232);

  ctx.strokeStyle = '#FFE8B5';
  ctx.lineWidth = 3;
  ctx.strokeRect(20, 20, 984, 216);

  // Crisp embossed typography
  ctx.textAlign = 'center';
  ctx.fillStyle = '#1E1608';
  ctx.font = '600 52px "Jost", sans-serif';
  ctx.letterSpacing = '12px';
  ctx.fillText('MAKE MY PERFUME', 512, 115);

  ctx.fillStyle = '#3E2E10';
  ctx.font = '500 32px "Jost", sans-serif';
  ctx.letterSpacing = '8px';
  ctx.fillText('BESPOKE ATELIER COFFRET', 512, 185);

  const tex = new THREE.CanvasTexture(canvas);
  tex.generateMipmaps = true;
  return tex;
}

export function Interactive3DGifting({ products }: Interactive3DGiftingProps) {
  const mountRef = useRef<HTMLDivElement>(null);
  const addProduct = useBag((s) => s.addProduct);
  const showToast = useToast((s) => s.show);

  // Form states
  const [inscription, setInscription] = useState('For Someone Special');
  const [packaging, setPackaging] = useState<PackagingType>('linen');
  const [selectedSlug, setSelectedSlug] = useState(products[0]?.slug ?? 'inspired-by-creed-aventus');

  const selectedProduct = products.find((p) => p.slug === selectedSlug) ?? products[0];

  // Three.js refs for real-time mutation
  const labelTextureRef = useRef<THREE.CanvasTexture | null>(null);
  const boxMeshRef = useRef<THREE.Mesh | null>(null);
  const lidMeshRef = useRef<THREE.Mesh | null>(null);

  // Redraw the high-resolution 2048x2048 2D label canvas with maximum legibility
  const updateLabelCanvas = (text: string, prodName: string) => {
    const canvas = document.createElement('canvas');
    canvas.width = 2048;
    canvas.height = 2048;
    const ctx = canvas.getContext('2d');
    if (!ctx) return null;

    // Background: Solid opaque luxury cotton paper stock
    ctx.fillStyle = '#FAF9F5';
    ctx.fillRect(0, 0, 2048, 2048);

    // Outer Gold Filigree Border
    ctx.strokeStyle = '#9E7A30';
    ctx.lineWidth = 22;
    ctx.strokeRect(60, 60, 1928, 1928);

    // Inner Delicate Gold Rule
    ctx.strokeStyle = '#D4B872';
    ctx.lineWidth = 8;
    ctx.strokeRect(98, 98, 1852, 1852);

    // 1. Atelier Header Brand
    ctx.textAlign = 'center';
    ctx.fillStyle = '#000000';
    ctx.strokeStyle = '#000000';
    ctx.lineWidth = 2;
    ctx.font = '700 84px "Jost", -apple-system, sans-serif';
    ctx.letterSpacing = '14px';
    ctx.fillText('MAKE MY PERFUME', 1024, 310);
    ctx.strokeText('MAKE MY PERFUME', 1024, 310);

    ctx.fillStyle = '#3A332A';
    ctx.font = '600 48px "Jost", -apple-system, sans-serif';
    ctx.letterSpacing = '8px';
    ctx.fillText('CHENNAI ATELIER', 1024, 405);

    // Divider Line
    ctx.strokeStyle = '#A88438';
    ctx.lineWidth = 6;
    ctx.beginPath();
    ctx.moveTo(340, 480);
    ctx.lineTo(1708, 480);
    ctx.stroke();

    // 2. Fragrance Title (Prominent, Bold, High-Contrast Serif)
    ctx.fillStyle = '#000000';
    ctx.strokeStyle = '#000000';
    ctx.lineWidth = 3;
    ctx.font = '700 132px "Cormorant Garamond", Georgia, serif';
    const displayTitle = prodName || 'Signature Edition';
    const cleanTitle = displayTitle.length > 24 ? displayTitle.slice(0, 22) + '...' : displayTitle;
    ctx.fillText(cleanTitle, 1024, 690);
    ctx.strokeText(cleanTitle, 1024, 690);

    // Subtitle indicator
    ctx.fillStyle = '#4A4237';
    ctx.font = 'italic 600 54px "Cormorant Garamond", Georgia, serif';
    ctx.fillText('Pure Extrait Concentration · Batch No. 01', 1024, 785);

    // 3. Bespoke Inscription Card (High-Contrast Hero Feature)
    ctx.fillStyle = '#EFE8D8';
    ctx.fillRect(160, 870, 1728, 520);
    ctx.strokeStyle = '#9E7A30';
    ctx.lineWidth = 8;
    ctx.strokeRect(160, 870, 1728, 520);

    ctx.fillStyle = '#5A4010';
    ctx.font = '700 50px "Jost", -apple-system, sans-serif';
    ctx.letterSpacing = '12px';
    ctx.fillText('BESPOKE DEDICATION', 1024, 985);

    // Inscription text in bold deep black calligraphy
    ctx.fillStyle = '#000000';
    ctx.strokeStyle = '#000000';
    ctx.lineWidth = 4;
    ctx.font = 'italic 700 156px "Cormorant Garamond", Georgia, serif';
    const cleanInscription = text.trim() ? `"${text.trim()}"` : '"Bespoke Edition"';
    ctx.fillText(cleanInscription, 1024, 1225);
    ctx.strokeText(cleanInscription, 1024, 1225);

    // 4. Footer Attributes
    ctx.fillStyle = '#1A1815';
    ctx.font = '700 64px "Jost", -apple-system, sans-serif';
    ctx.letterSpacing = '10px';
    ctx.fillText('100 ML · EXTRAIT DE PARFUM', 1024, 1660);

    ctx.fillStyle = '#6E6456';
    ctx.font = '600 42px "Jost", -apple-system, sans-serif';
    ctx.letterSpacing = '6px';
    ctx.fillText('HAND-COMPOUNDED IN BESPOKE COFFRET', 1024, 1750);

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
    const cfg = PACKAGING_CONFIG[packaging];
    if (boxMeshRef.current) {
      const mat = boxMeshRef.current.material as THREE.MeshStandardMaterial;
      if (mat) {
        mat.color.setHex(cfg.color);
        mat.roughness = cfg.roughness;
        mat.metalness = cfg.metalness;
        mat.needsUpdate = true;
      }
    }
    if (lidMeshRef.current) {
      const mat = lidMeshRef.current.material as THREE.MeshStandardMaterial;
      if (mat) {
        mat.color.setHex(cfg.color);
        mat.roughness = cfg.roughness;
        mat.metalness = cfg.metalness;
        mat.needsUpdate = true;
      }
    }
  }, [packaging]);

  // Setup Three.js WebGL scene
  useEffect(() => {
    const container = mountRef.current;
    if (!container) return;

    let width = container.clientWidth || 500;
    let height = container.clientHeight || 540;

    // Scene & Camera: Small, neat, perfectly framed proportions with generous breathing room
    const scene = new THREE.Scene();
    const camera = new THREE.PerspectiveCamera(25, width / height, 0.1, 100);
    camera.position.set(0, 0.28, 7.2);

    // Renderer with ACES ToneMapping & PMREM Studio Reflections
    const renderer = new THREE.WebGLRenderer({
      alpha: true,
      antialias: true,
      powerPreference: 'high-performance',
    });
    renderer.setSize(width, height);
    renderer.setPixelRatio(Math.min(window.devicePixelRatio, 2));
    renderer.toneMapping = THREE.ACESFilmicToneMapping;
    renderer.toneMappingExposure = 1.15;
    container.appendChild(renderer.domElement);

    // Photorealistic Studio Environment Map
    const pmremGenerator = new THREE.PMREMGenerator(renderer);
    pmremGenerator.compileEquirectangularShader();
    const roomEnv = new RoomEnvironment();
    scene.environment = pmremGenerator.fromScene(roomEnv, 0.04).texture;

    // Balanced Three-Point Studio Lighting
    const ambientLight = new THREE.AmbientLight(0xfcf8f2, 1.1);
    scene.add(ambientLight);

    const keyLight = new THREE.DirectionalLight(0xfff6ec, 2.2);
    keyLight.position.set(3.2, 4.2, 3.8);
    scene.add(keyLight);

    const softFill = new THREE.DirectionalLight(0xf2e7d5, 1.2);
    softFill.position.set(-3.2, 2.0, 2.8);
    scene.add(softFill);

    const rimLight = new THREE.DirectionalLight(0xffe5ad, 1.8);
    rimLight.position.set(1.5, 3.5, -3.2);
    scene.add(rimLight);

    // Root Group for interactive rotation
    const modelGroup = new THREE.Group();
    scene.add(modelGroup);

    // ── 0. Grounded Contact Shadow ───────────────────────────────────
    const shadowTex = createShadowTexture();
    if (shadowTex) {
      const shadowGeo = new THREE.PlaneGeometry(2.8, 2.5);
      const shadowMat = new THREE.MeshBasicMaterial({
        map: shadowTex,
        transparent: true,
        opacity: 0.65,
        depthWrite: false,
      });
      const shadowMesh = new THREE.Mesh(shadowGeo, shadowMat);
      shadowMesh.rotation.x = -Math.PI / 2;
      shadowMesh.position.set(0, -0.74, -0.05);
      modelGroup.add(shadowMesh);
    }

    // ── 1. Realistic Rigid Coffret Gift Box ───────────────────────────
    const cfg = PACKAGING_CONFIG[packaging];

    // Rigid Base Tray (Neat, sleek, low profile luxury coffret)
    const boxGeo = new RoundedBoxGeometry(1.68, 0.24, 1.48, 4, 0.035);
    const boxMat = new THREE.MeshStandardMaterial({
      color: cfg.color,
      roughness: cfg.roughness,
      metalness: cfg.metalness,
    });
    const linenBump = createLinenPaperTexture('#FFFFFF');
    if (linenBump) {
      linenBump.repeat.set(4, 4);
      boxMat.bumpMap = linenBump;
      boxMat.bumpScale = 0.006;
    }
    const boxMesh = new THREE.Mesh(boxGeo, boxMat);
    boxMesh.position.set(0, -0.58, -0.05);
    boxMeshRef.current = boxMesh;
    modelGroup.add(boxMesh);

    // Luxury Inner Gold Shoulder (Rigid Box Neck)
    const shoulderGeo = new RoundedBoxGeometry(1.60, 0.12, 1.40, 3, 0.025);
    const goldMat = new THREE.MeshStandardMaterial({
      color: 0xd4af37,
      metalness: 0.9,
      roughness: 0.2,
    });
    const shoulderMesh = new THREE.Mesh(shoulderGeo, goldMat);
    shoulderMesh.position.set(0, -0.44, -0.05);
    modelGroup.add(shoulderMesh);

    // Plush Velvet Bed (Die-cut Interior Cushion)
    const cushionGeo = new RoundedBoxGeometry(1.56, 0.06, 1.36, 3, 0.02);
    const cushionMat = new THREE.MeshStandardMaterial({
      color: 0x111012,
      roughness: 0.96,
      metalness: 0.02,
    });
    const cushionMesh = new THREE.Mesh(cushionGeo, cushionMat);
    cushionMesh.position.set(0, -0.40, -0.05);
    modelGroup.add(cushionMesh);

    // Embossed Gold Front Plaque
    const plaqueTex = createBoxPlaqueTexture();
    if (plaqueTex) {
      const plaqueGeo = new THREE.PlaneGeometry(0.78, 0.14);
      const plaqueMat = new THREE.MeshStandardMaterial({
        map: plaqueTex,
        roughness: 0.3,
        metalness: 0.75,
      });
      const plaqueMesh = new THREE.Mesh(plaqueGeo, plaqueMat);
      plaqueMesh.position.set(0, -0.58, 0.695);
      modelGroup.add(plaqueMesh);
    }

    // Matching Rigid Lid Tilted Elegantly Behind the Base
    const lidGeo = new RoundedBoxGeometry(1.72, 0.24, 0.16, 4, 0.035);
    const lidMat = new THREE.MeshStandardMaterial({
      color: cfg.color,
      roughness: cfg.roughness,
      metalness: cfg.metalness,
    });
    if (linenBump) {
      lidMat.bumpMap = linenBump;
      lidMat.bumpScale = 0.006;
    }
    const lidMesh = new THREE.Mesh(lidGeo, lidMat);
    lidMesh.rotation.x = -0.32;
    lidMesh.position.set(0, -0.22, -0.80);
    lidMeshRef.current = lidMesh;
    modelGroup.add(lidMesh);

    // Gold Wax Ribbon Detail on Lid
    const lidRibbonGeo = new THREE.BoxGeometry(0.18, 0.26, 0.17);
    const lidRibbonMat = new THREE.MeshStandardMaterial({
      color: 0x8b1e2a,
      roughness: 0.4,
      metalness: 0.2,
    });
    const lidRibbon = new THREE.Mesh(lidRibbonGeo, lidRibbonMat);
    lidRibbon.position.set(0, 0, 0);
    lidMesh.add(lidRibbon);

    // ── 2. Realistic Luxury Perfume Flacon ─────────────────────────────
    const bottleGroup = new THREE.Group();
    bottleGroup.position.set(0, 0.12, -0.05);

    // Outer Heavy Crystal Glass Cylinder (solid, weighted, crystal base)
    const glassGeo = new THREE.CylinderGeometry(0.39, 0.39, 1.02, 48);
    const glassMat = new THREE.MeshPhysicalMaterial({
      color: 0xffffff,
      transmission: 0.95,
      opacity: 1,
      transparent: true,
      roughness: 0.02,
      ior: 1.52,
      thickness: 0.9,
      specularIntensity: 1.0,
      clearcoat: 1.0,
      clearcoatRoughness: 0.02,
    });
    const glassMesh = new THREE.Mesh(glassGeo, glassMat);
    glassMesh.renderOrder = 1;
    bottleGroup.add(glassMesh);

    // Golden Extrait Liquid with Meniscus (elevated base for heavy crystal glass foot)
    const liquidGeo = new THREE.CylinderGeometry(0.34, 0.34, 0.70, 36);
    const liquidMat = new THREE.MeshPhysicalMaterial({
      color: 0xd99836,
      transmission: 0.72,
      opacity: 0.95,
      transparent: true,
      roughness: 0.06,
      ior: 1.35,
    });
    const liquidMesh = new THREE.Mesh(liquidGeo, liquidMat);
    liquidMesh.position.y = -0.04;
    liquidMesh.renderOrder = 2;
    bottleGroup.add(liquidMesh);

    // Fine Gold Dip Tube
    const tubeGeo = new THREE.CylinderGeometry(0.008, 0.008, 0.78, 16);
    const tubeMat = new THREE.MeshStandardMaterial({
      color: 0xd4af37,
      metalness: 0.9,
      roughness: 0.18,
    });
    const tubeMesh = new THREE.Mesh(tubeGeo, tubeMat);
    tubeMesh.position.y = -0.02;
    tubeMesh.renderOrder = 3;
    bottleGroup.add(tubeMesh);

    // Polished Mirror Gold Atomizer Collar
    const collarGeo = new THREE.CylinderGeometry(0.14, 0.18, 0.12, 36);
    const collarMesh = new THREE.Mesh(collarGeo, goldMat);
    collarMesh.position.y = 0.56;
    collarMesh.renderOrder = 4;
    bottleGroup.add(collarMesh);

    // Refined Knurled Gold Cap
    const capGeo = new THREE.CylinderGeometry(0.16, 0.165, 0.34, 36);
    const capMesh = new THREE.Mesh(capGeo, goldMat);
    capMesh.position.y = 0.78;
    capMesh.renderOrder = 4;
    bottleGroup.add(capMesh);

    // ── 3. Real-Time Laser-Sharp Opaque 3D Label ────────────────────
    const initialCanvas = updateLabelCanvas(inscription, selectedProduct?.name ?? '');
    const labelTexture = new THREE.CanvasTexture(initialCanvas!);
    labelTexture.generateMipmaps = true;
    labelTexture.minFilter = THREE.LinearMipmapLinearFilter;
    labelTexture.magFilter = THREE.LinearFilter;
    labelTexture.anisotropy = renderer.capabilities.getMaxAnisotropy();
    labelTextureRef.current = labelTexture;

    // Curved front label panel (radius 0.395 sits cleanly outside the outer glass)
    const labelGeo = new THREE.CylinderGeometry(
      0.395,
      0.395,
      0.64,
      36,
      1,
      true,
      -Math.PI / 3.4,
      Math.PI / 1.7
    );
    // Opaque canvas with transparent material: keeps label out of Three.js physical transmission buffer, eliminating cylindrical lens refraction ghosting
    const labelMat = new THREE.MeshBasicMaterial({
      map: labelTexture,
      side: THREE.FrontSide,
      transparent: true,
      depthTest: true,
      depthWrite: true,
    });
    const labelMesh = new THREE.Mesh(labelGeo, labelMat);
    labelMesh.position.y = -0.02;
    labelMesh.renderOrder = 10;
    bottleGroup.add(labelMesh);

    modelGroup.add(bottleGroup);

    // ── 4. Interactive Drag & Momentum Orbit ──────────────────────────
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

      targetRotationY += deltaX * 0.007;
      targetRotationX += deltaY * 0.004;
      // Clamp pitch so presentation doesn't flip
      targetRotationX = Math.max(-0.2, Math.min(0.32, targetRotationX));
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

      // Subtle, refined idle drift when not dragging
      if (!isDragging) {
        targetRotationY += 0.0016;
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
      pmremGenerator.dispose();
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
          <span className={styles.dragHint}>Drag in any direction to rotate coffret</span>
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
