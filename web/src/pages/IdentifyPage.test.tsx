import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router-dom';
import IdentifyPage from './IdentifyPage';
import { plantIdService } from '../services/plantIdService';
import { myPlantsService } from '../services/myPlantsService';
import { uploadPostImage } from '../services/forumService';
import type { PlantIdentificationResult } from '@/types';

// vi.hoisted: the vi.mock factories are hoisted above the imports, so they
// cannot close over a plain top-level const.
const { mockNavigate } = vi.hoisted(() => ({ mockNavigate: vi.fn() }));
vi.mock('react-router-dom', async (importOriginal) => {
  const actual = await importOriginal<typeof import('react-router-dom')>();
  return { ...actual, useNavigate: () => mockNavigate };
});

// Mutable so a single test can exercise the signed-out branch; reset per test.
const { authState } = vi.hoisted(() => ({ authState: { isAuthenticated: true } }));
vi.mock('../contexts/AuthContext', () => ({
  useAuth: () => authState,
}));

vi.mock('../services/plantIdService', () => ({
  plantIdService: { identifyPlant: vi.fn() },
}));

vi.mock('../services/myPlantsService', () => ({
  myPlantsService: { create: vi.fn() },
}));

// "Ask the community" uploads the photo through the forum image endpoint.
vi.mock('../services/forumService', () => ({ uploadPostImage: vi.fn() }));

// FileUpload owns a real <input type=file>; the page only needs the callback.
vi.mock('../components/PlantIdentification/FileUpload', () => ({
  default: ({ onFileSelect }: { onFileSelect: (f: File | null) => void }) => (
    <input
      type="file"
      aria-label="upload"
      onChange={(e) => onFileSelect(e.target.files?.[0] ?? null)}
    />
  ),
}));

/**
 * Audit M26 (todo 278). The save-failure live region is the reason this file
 * exists: it was the one migrated site whose region sat inside a conditionally
 * rendered ancestor, which makes "persistent" a lie — the node is recreated
 * along with its content, and a screen reader announces nothing.
 */
describe('IdentifyPage', () => {
  beforeEach(() => {
    mockNavigate.mockReset();
  });

  it('mounts the save-error live region on first paint, before any results exist', () => {
    const { container } = render(
      <MemoryRouter>
        <IdentifyPage />
      </MemoryRouter>
    );

    // No file chosen, no results, nothing loading — the region must still be here.
    expect(screen.queryByText(/identify another plant/i)).not.toBeInTheDocument();

    const region = container.querySelector('[aria-live="assertive"]');
    expect(region).toBeInTheDocument();
    expect(region).toHaveTextContent('');
    expect(region).toHaveClass('sr-only');
  });

  it('does not use role="alert" — the anti-pattern this replaced', () => {
    render(
      <MemoryRouter>
        <IdentifyPage />
      </MemoryRouter>
    );

    expect(screen.queryByRole('alert')).not.toBeInTheDocument();
  });

  /**
   * "Ask the community" (audit M6) — the flagship loop's entry point. The photo
   * is uploaded HERE so only JSON crosses into router state and an upload
   * failure lands on this page, not at composer submit.
   */
  describe('Ask the community', () => {
    const RESULTS: PlantIdentificationResult = {
      plant_name: 'Swiss cheese plant',
      confidence: 0.82,
      source: 'plant_id',
      suggestions: [
        {
          plant_name: 'Swiss cheese plant',
          scientific_name: 'Monstera deliciosa',
          probability: 0.82,
          source: 'plant_id',
        },
        {
          plant_name: 'Heartleaf philodendron',
          scientific_name: 'Philodendron hederaceum',
          probability: 0.11,
          source: 'plant_id',
        },
      ],
    };

    async function identify() {
      const file = new File(['x'], 'plant.jpg', { type: 'image/jpeg' });
      await userEvent.upload(screen.getByLabelText('upload'), file);
      await userEvent.click(screen.getByRole('button', { name: /identify plant/i }));
      return screen.findByRole('button', { name: /ask the community/i });
    }

    beforeEach(() => {
      authState.isAuthenticated = true;
      vi.mocked(plantIdService.identifyPlant).mockResolvedValue(RESULTS);
      vi.mocked(uploadPostImage).mockReset();
    });

    it('uploads the photo, then hands the top candidates to the composer', async () => {
      vi.mocked(uploadPostImage).mockResolvedValue({
        id: 42,
        url: 'http://localhost:8000/media/images/plant.jpg',
        alt: 'plant.jpg',
        decorative: false,
        width: 800,
        height: 600,
      });
      render(
        <MemoryRouter>
          <IdentifyPage />
        </MemoryRouter>
      );

      await userEvent.click(await identify());

      await waitFor(() =>
        expect(mockNavigate).toHaveBeenCalledWith('/forum/new-thread', {
          state: {
            identification: {
              image_id: 42,
              provider: 'plant_id',
              candidates: [
                {
                  name: 'Swiss cheese plant',
                  scientific_name: 'Monstera deliciosa',
                  confidence: 0.82,
                },
                {
                  name: 'Heartleaf philodendron',
                  scientific_name: 'Philodendron hederaceum',
                  confidence: 0.11,
                },
              ],
            },
            identificationPreviewUrl: 'http://localhost:8000/media/images/plant.jpg',
          },
        })
      );
    });

    it('sends a signed-out user to log in instead of a 401 upload', async () => {
      // Anonymous identification is allowed in DEBUG, but POST /forum/images/
      // is not — without this gate the button would just fail.
      authState.isAuthenticated = false;
      render(
        <MemoryRouter>
          <IdentifyPage />
        </MemoryRouter>
      );

      await userEvent.click(await identify());

      expect(mockNavigate).toHaveBeenCalledWith('/login', { state: { from: '/identify' } });
      expect(uploadPostImage).not.toHaveBeenCalled();
    });

    it('surfaces an upload failure here, and does not navigate', async () => {
      vi.mocked(uploadPostImage).mockRejectedValue(new Error('Upload failed'));
      const { container } = render(
        <MemoryRouter>
          <IdentifyPage />
        </MemoryRouter>
      );

      await userEvent.click(await identify());

      await waitFor(() =>
        expect(container.querySelector('[aria-live="assertive"]')).toHaveTextContent(
          'Upload failed'
        )
      );
      expect(mockNavigate).not.toHaveBeenCalledWith('/forum/new-thread', expect.anything());
    });
  });

  /** todo 313: suggestion items only ever carry `probability`, never `confidence`. */
  describe('Add to My Plants', () => {
    const REAL_SHAPE_RESULTS: PlantIdentificationResult = {
      plant_name: 'Monstera deliciosa',
      confidence: 0.99,
      source: 'plant_id',
      suggestions: [
        {
          plant_name: 'Monstera deliciosa',
          scientific_name: 'Monstera deliciosa',
          common_names: ['Swiss cheese plant'],
          probability: 0.99,
          source: 'plant_id',
          // Deliberately no `confidence` key — the real API never sends one
          // on suggestion items.
        },
      ],
    };

    const identifyFirst = async () => {
      const file = new File(['x'], 'plant.jpg', { type: 'image/jpeg' });
      await userEvent.upload(screen.getByLabelText('upload'), file);
      await userEvent.click(screen.getByRole('button', { name: /identify plant/i }));
    };

    beforeEach(() => {
      authState.isAuthenticated = true;
      vi.mocked(plantIdService.identifyPlant).mockResolvedValue(REAL_SHAPE_RESULTS);
      vi.mocked(myPlantsService.create).mockReset();
    });

    it('adds to My Plants and links to the plant', async () => {
      vi.mocked(myPlantsService.create).mockResolvedValue({
        uuid: 'plant-uuid-1',
      } as unknown as Awaited<ReturnType<typeof myPlantsService.create>>);
      render(
        <MemoryRouter>
          <IdentifyPage />
        </MemoryRouter>
      );

      await identifyFirst();
      await userEvent.click(await screen.findByRole('button', { name: /add to my plants/i }));

      await waitFor(() =>
        expect(myPlantsService.create).toHaveBeenCalledWith({
          common_name: 'Swiss cheese plant',
          scientific_name: 'Monstera deliciosa',
        })
      );
      const link = await screen.findByRole('link', { name: /added · open/i });
      expect(link).toHaveAttribute('href', '/my-plants/plant-uuid-1');
    });

    it('falls back to the plant name when there is no common name', async () => {
      vi.mocked(plantIdService.identifyPlant).mockResolvedValue({
        ...REAL_SHAPE_RESULTS,
        suggestions: [{ ...REAL_SHAPE_RESULTS.suggestions![0], common_names: undefined }],
      });
      vi.mocked(myPlantsService.create).mockResolvedValue({
        uuid: 'u2',
      } as unknown as Awaited<ReturnType<typeof myPlantsService.create>>);
      render(
        <MemoryRouter>
          <IdentifyPage />
        </MemoryRouter>
      );

      await identifyFirst();
      await userEvent.click(await screen.findByRole('button', { name: /add to my plants/i }));

      await waitFor(() =>
        expect(myPlantsService.create).toHaveBeenCalledWith({
          common_name: 'Monstera deliciosa',
          scientific_name: 'Monstera deliciosa',
        })
      );
    });

    it('falls back to the plant name when the common name is blank', async () => {
      vi.mocked(plantIdService.identifyPlant).mockResolvedValue({
        ...REAL_SHAPE_RESULTS,
        suggestions: [{ ...REAL_SHAPE_RESULTS.suggestions![0], common_names: ['  '] }],
      });
      vi.mocked(myPlantsService.create).mockResolvedValue({
        uuid: 'u3',
      } as unknown as Awaited<ReturnType<typeof myPlantsService.create>>);
      render(
        <MemoryRouter>
          <IdentifyPage />
        </MemoryRouter>
      );

      await identifyFirst();
      await userEvent.click(await screen.findByRole('button', { name: /add to my plants/i }));

      await waitFor(() =>
        expect(myPlantsService.create).toHaveBeenCalledWith({
          common_name: 'Monstera deliciosa',
          scientific_name: 'Monstera deliciosa',
        })
      );
    });

    it('sends the binomial for a PlantNet-only suggestion, whose plant_name is a common name', async () => {
      // combined_identification_service: a PlantNet-only entry is
      // plant_name = commonNames[0], scientific_name = the binomial.
      vi.mocked(plantIdService.identifyPlant).mockResolvedValue({
        ...REAL_SHAPE_RESULTS,
        suggestions: [
          {
            plant_name: 'Snake plant',
            scientific_name: 'Dracaena trifasciata',
            common_names: ['Snake plant', "Mother-in-law's tongue"],
            probability: 0.71,
            source: 'plantnet',
          },
        ],
      });
      vi.mocked(myPlantsService.create).mockResolvedValue({
        uuid: 'u4',
      } as unknown as Awaited<ReturnType<typeof myPlantsService.create>>);
      render(
        <MemoryRouter>
          <IdentifyPage />
        </MemoryRouter>
      );

      await identifyFirst();
      await userEvent.click(await screen.findByRole('button', { name: /add to my plants/i }));

      await waitFor(() =>
        expect(myPlantsService.create).toHaveBeenCalledWith({
          common_name: 'Snake plant',
          scientific_name: 'Dracaena trifasciata',
        })
      );
    });

    it('surfaces a failure in the live region', async () => {
      vi.mocked(myPlantsService.create).mockRejectedValue(new Error('Save failed'));
      const { container } = render(
        <MemoryRouter>
          <IdentifyPage />
        </MemoryRouter>
      );

      await identifyFirst();
      await userEvent.click(await screen.findByRole('button', { name: /add to my plants/i }));

      await waitFor(() =>
        expect(container.querySelector('[aria-live="assertive"]')).toHaveTextContent('Save failed')
      );
    });

    it('sends a signed-out user to log in instead of saving', async () => {
      authState.isAuthenticated = false;
      render(
        <MemoryRouter>
          <IdentifyPage />
        </MemoryRouter>
      );

      await identifyFirst();
      const link = await screen.findByRole('link', { name: /sign in to add to my plants/i });
      expect(link).toHaveAttribute('href', '/login');
      expect(screen.queryByRole('button', { name: /add to my plants/i })).not.toBeInTheDocument();
      expect(myPlantsService.create).not.toHaveBeenCalled();
    });
  });
});
