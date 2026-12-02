// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen } from '@testing-library/react';
import { createMemoryRouter, RouterProvider } from 'react-router';
import type { ReactNode } from 'react';
import { SiteHeader } from './SiteHeader';
import { SiteFooter } from './SiteFooter';
import { SearchOverlay } from './SearchOverlay';
import { Drydown } from './Drydown';
import Collection from '../pages/Collection';
import Profile from '../pages/Profile';
import type { Product } from '../data/catalog';
import { useCustomerAuth } from '../store/customerAuth';

afterEach(() => {
  cleanup();
  window.localStorage.clear();
  vi.restoreAllMocks();
});

const inRouter = (ui: ReactNode) =>
  render(<RouterProvider router={createMemoryRouter([{ path: '/', element: ui }])} />);

describe('SiteHeader', () => {
  it('does not render a search input on the left side of the header', () => {
    inRouter(<SiteHeader />);
    // The main header .lead section on the left should only contain the mobile menu toggle, not a search input
    const leadSection = document.querySelector('header [class*="lead"]');
    expect(leadSection).toBeTruthy();
    expect(leadSection?.querySelector('input')).toBeNull();
  });

  it('renders the search icon button on the right to open SearchOverlay', () => {
    inRouter(<SiteHeader />);
    const searchBtn = screen.getByRole('button', { name: /search fragrances/i });
    expect(searchBtn).toBeTruthy();
  });
});

describe('SiteFooter', () => {
  it('does NOT contain "Admin Portal Login" in Support column', () => {
    inRouter(<SiteFooter />);
    const supportNav = screen.getByRole('navigation', { name: 'Support' });
    expect(supportNav).toBeTruthy();
    const linksInSupport = Array.from(supportNav.querySelectorAll('a')).map((a) => a.textContent?.trim());
    expect(linksInSupport).toContain('FAQs');
    expect(linksInSupport).toContain('Track Order');
    expect(linksInSupport).toContain('Store Locator');
    expect(linksInSupport).not.toContain('Admin Portal Login');
  });

  it('renders "Admin Portal Login" in the bottom legal row linking to /admin', () => {
    inRouter(<SiteFooter />);
    const adminLink = screen.getByRole('link', { name: 'Admin Portal Login' });
    expect(adminLink).toBeTruthy();
    expect(adminLink.getAttribute('href')).toBe('/admin');
  });
});

describe('SearchOverlay', () => {
  it('renders search input, favorites, and categories when open', () => {
    inRouter(<SearchOverlay open={true} onClose={() => {}} />);
    expect(screen.getByPlaceholderText('Search for products & more')).toBeTruthy();
    expect(screen.getByText('Current Favourites')).toBeTruthy();
    expect(screen.getByText('Explore Make My Perfume')).toBeTruthy();
  });

  it('filters results live based on user input spelling and notes', async () => {
    inRouter(<SearchOverlay open={true} onClose={() => {}} />);
    const input = screen.getByPlaceholderText('Search for products & more');

    // Type 'citrus'
    fireEvent.change(input, { target: { value: 'citrus' } });
    expect(await screen.findByText(/Possible Results/i)).toBeTruthy();
    expect(await screen.findByRole('link', { name: /Citrus Noir/i })).toBeTruthy();

    // Type 'vetiver'
    fireEvent.change(input, { target: { value: 'vetiver' } });
    expect(await screen.findByRole('link', { name: /Citrus Noir/i })).toBeTruthy();

    // Type nonexistent term
    fireEvent.change(input, { target: { value: 'xyzunknownfragrance123' } });
    expect(await screen.findByText(/No exact match found/i)).toBeTruthy();
  });
});

describe('Profile customer logout confirmation', () => {
  it('asks for confirmation before logging the customer out', async () => {
    useCustomerAuth.setState({
      user: { id: 'cust-1', email: 'meera@example.com', fullName: 'Meera Krishnan' },
      initialized: true,
      loading: false,
    });

    inRouter(<Profile />);
    expect(screen.getByText(/Signed in as/i)).toBeTruthy();
    expect(screen.getByText('meera@example.com')).toBeTruthy();

    const signOutBtn = screen.getByRole('button', { name: 'Sign out' });
    expect(signOutBtn).toBeTruthy();

    // Click Sign out -> Confirmation prompt is presented
    fireEvent.click(signOutBtn);
    expect(screen.getByText('Are you sure you want to sign out?')).toBeTruthy();
    expect(screen.getByRole('button', { name: 'Yes, sign out' })).toBeTruthy();
    const cancelBtn = screen.getByRole('button', { name: 'Cancel' });
    expect(cancelBtn).toBeTruthy();

    // Click Cancel -> Confirmation box closes and user remains signed in
    fireEvent.click(cancelBtn);
    expect(screen.queryByText('Are you sure you want to sign out?')).toBeNull();
    expect(screen.getByRole('button', { name: 'Sign out' })).toBeTruthy();
  });
});

function makeFixtureProducts(count: number): Product[] {
  return Array.from({ length: count }, (_, i) => ({
    id: `prod-${i + 1}`,
    slug: `scent-${String(i + 1).padStart(3, '0')}`,
    name: `Scent ${i + 1}`,
    collection: 'Oud',
    tagline: `Tagline ${i + 1}`,
    description: `Description ${i + 1}`,
    price: 990 + i,
    sizeMl: 50,
    sku: `MMP-TEST-${i + 1}`,
    notes: { top: ['Bergamot'], heart: ['Oud'], base: ['Amber'] },
    provenance: { source: 'supabase', confirmed: true, ref: 'test', retrieved: '' },
    families: ['Oud'],
    variants: [{ sku: `MMP-TEST-${i + 1}`, sizeMl: 50, price: 990 + i }],
  }));
}

describe('Large-catalogue scalability (Phase 1)', () => {
  it('Collection paginates 60 products at 24 per page and advances on Show more', async () => {
    const bulk = makeFixtureProducts(60);
    const router = createMemoryRouter(
      [
        {
          path: '/collection',
          element: <Collection />,
          HydrateFallback: () => null,
          loader: () => ({
            products: bulk,
            families: ['Oud'],
            categories: [],
            fragranceTypes: [],
            sizes: [50],
          }),
        },
      ],
      { initialEntries: ['/collection'] },
    );

    render(<RouterProvider router={router} />);
    expect(await screen.findByText(/Showing 24 of 60 fragrances/i)).toBeTruthy();
    const grid = document.querySelector('ul[class*="grid"]');
    expect(grid?.querySelectorAll(':scope > li')).toHaveLength(24);
    expect(screen.queryByRole('heading', { name: 'Scent 25' })).toBeNull();

    fireEvent.click(screen.getByRole('button', { name: /Show more/i }));

    expect(await screen.findByText(/Showing 48 of 60 fragrances/i)).toBeTruthy();
    expect(grid?.querySelectorAll(':scope > li')).toHaveLength(48);
    expect(screen.getByRole('heading', { name: 'Scent 25' })).toBeTruthy();
  });

  it('Drydown caps scent chooser radios at 6 even when given 60 products', () => {
    Object.defineProperty(window, 'matchMedia', {
      writable: true,
      configurable: true,
      value: vi.fn().mockImplementation((query: string) => ({
        matches: false,
        media: query,
        addEventListener: vi.fn(),
        removeEventListener: vi.fn(),
      })),
    });

    const bulk = makeFixtureProducts(60);
    inRouter(<Drydown products={bulk} />);
    expect(screen.getAllByRole('radio')).toHaveLength(6);
  });
});

