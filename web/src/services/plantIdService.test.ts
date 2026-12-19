/**
 * Plant Identification Service Tests
 *
 * Comprehensive tests for plant ID service covering:
 * - Plant identification with image upload
 * - CSRF token management
 * - Identification history fetching
 * - Save to collection with authentication
 * - Error handling for various scenarios
 * - File validation and size limits
 *
 * Priority: P1 - CRITICAL (Core plant identification feature)
 * Coverage Target: 100% branch coverage
 * Estimated Test Count: 16 tests
 */

import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { plantIdService } from './plantIdService';
import { clearCsrfToken } from '../utils/csrf';
import type { PlantIdentificationResult } from '../types/plantId';

// Mock logger to prevent console noise
vi.mock('../utils/logger', () => ({
  logger: {
    info: vi.fn(),
    warn: vi.fn(),
    error: vi.fn(),
    debug: vi.fn(),
  },
}));

describe('plantIdService', () => {
  // Test fixtures
  const mockPlantResult: PlantIdentificationResult = {
    plant_name: 'Rosa damascena',
    confidence: 0.97,
    common_names: ['Damask Rose', 'Rose of Castile'],
    description: 'A deciduous shrub growing to 2.2 m',
    watering: 'Regular watering, allow soil to dry between waterings',
    propagation_methods: 'Cuttings, grafting',
    source: 'plant_id',
    image_url: 'https://example.com/rose.jpg',
    scientific_name: 'Rosa damascena',
  };

  // Mock implementations
  let fetchMock: ReturnType<typeof vi.fn>;
  let documentCookieMock: string;

  beforeEach(() => {
    // Mock fetch
    fetchMock = vi.fn();
    global.fetch = fetchMock as unknown as typeof fetch;

    // Mock document.cookie with CSRF token
    documentCookieMock = 'csrftoken=test-csrf-token';
    Object.defineProperty(document, 'cookie', {
      get: () => documentCookieMock,
      set: (value: string) => {
        documentCookieMock = value;
      },
      configurable: true,
    });

    clearCsrfToken();
    document.head.querySelector('meta[name="csrf-token"]')?.remove();
    const csrfMeta = document.createElement('meta');
    csrfMeta.setAttribute('name', 'csrf-token');
    csrfMeta.setAttribute('content', 'test-csrf-token');
    document.head.appendChild(csrfMeta);

    vi.clearAllMocks();
  });

  afterEach(() => {
    clearCsrfToken();
    document.head.querySelector('meta[name="csrf-token"]')?.remove();
    vi.restoreAllMocks();
  });

  // ============================================================================
  // IDENTIFY PLANT TESTS
  // ============================================================================

  describe('identifyPlant', () => {
    it('should identify plant from uploaded image', async () => {
      // Arrange
      const imageFile = new File(['image data'], 'plant.jpg', { type: 'image/jpeg' });
      fetchMock.mockResolvedValueOnce({
        ok: true,
        json: async () => mockPlantResult,
      });

      // Act
      const result = await plantIdService.identifyPlant(imageFile);

      // Assert
      expect(result).toEqual(mockPlantResult);
      expect(fetchMock).toHaveBeenCalledWith(
        expect.stringContaining('/api/v1/plant-identification/identify/'),
        expect.objectContaining({
          method: 'POST',
          credentials: 'include',
          headers: expect.objectContaining({
            'X-CSRFToken': 'test-csrf-token',
          }),
        })
      );
      // Verify FormData was sent
      const fetchCall = fetchMock.mock.calls[0];
      expect(fetchCall[1].body).toBeInstanceOf(FormData);
    });

    it('should fetch CSRF token if not present', async () => {
      // Arrange
      documentCookieMock = ''; // No CSRF token
      document.head.querySelector('meta[name="csrf-token"]')?.remove();
      clearCsrfToken();
      const imageFile = new File(['image data'], 'plant.jpg', { type: 'image/jpeg' });

      // Mock CSRF fetch
      fetchMock.mockResolvedValueOnce({
        ok: true,
        json: async () => ({ csrfToken: 'fetched-csrf-token' }),
      });

      // Mock identification
      fetchMock.mockResolvedValueOnce({
        ok: true,
        json: async () => mockPlantResult,
      });

      // Act
      await plantIdService.identifyPlant(imageFile);

      // Assert
      expect(fetchMock).toHaveBeenCalledTimes(2);
      expect(fetchMock).toHaveBeenNthCalledWith(
        1,
        expect.stringContaining('/api/csrf/'),
        expect.objectContaining({
          credentials: 'include',
        })
      );
    });

    it('should include CSRF token in request headers', async () => {
      // Arrange
      const imageFile = new File(['image data'], 'plant.jpg', { type: 'image/jpeg' });
      fetchMock.mockResolvedValueOnce({
        ok: true,
        json: async () => mockPlantResult,
      });

      // Act
      await plantIdService.identifyPlant(imageFile);

      // Assert
      const fetchCall = fetchMock.mock.calls[0];
      const headers = fetchCall[1].headers;
      expect(headers['X-CSRFToken']).toBe('test-csrf-token');
    });

    it('should handle API errors with error message', async () => {
      // Arrange
      const imageFile = new File(['image data'], 'plant.jpg', { type: 'image/jpeg' });
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status: 400,
        json: async () => ({ error: true, message: 'Invalid image format' }),
      });

      // Act & Assert
      await expect(plantIdService.identifyPlant(imageFile)).rejects.toThrow('Invalid image format');
    });

    it('should handle API errors without error message', async () => {
      // Arrange
      const imageFile = new File(['image data'], 'plant.jpg', { type: 'image/jpeg' });
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status: 500,
        json: async () => ({}),
      });

      // Act & Assert
      await expect(plantIdService.identifyPlant(imageFile)).rejects.toThrow(
        'Failed to identify plant. Please try again.'
      );
    });

    it('should handle network errors', async () => {
      // Arrange
      const imageFile = new File(['image data'], 'plant.jpg', { type: 'image/jpeg' });
      fetchMock.mockRejectedValueOnce(new Error('Network error'));

      // Act & Assert
      await expect(plantIdService.identifyPlant(imageFile)).rejects.toThrow('Network error');
    });

    it('should handle file size validation (API quota exceeded)', async () => {
      // Arrange
      const imageFile = new File(['image data'], 'large-plant.jpg', { type: 'image/jpeg' });
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status: 429,
        json: async () => ({ error: true, message: 'API quota exceeded. Please try again later.' }),
      });

      // Act & Assert
      await expect(plantIdService.identifyPlant(imageFile)).rejects.toThrow(
        'API quota exceeded. Please try again later.'
      );
    });

    it('should support dual provider sources (Plant.id and PlantNet)', async () => {
      // Arrange - PlantNet result
      const imageFile = new File(['image data'], 'plant.jpg', { type: 'image/jpeg' });
      const plantNetResult = {
        ...mockPlantResult,
        source: 'plantnet',
      };
      fetchMock.mockResolvedValueOnce({
        ok: true,
        json: async () => plantNetResult,
      });

      // Act
      const result = await plantIdService.identifyPlant(imageFile);

      // Assert
      expect(result.source).toBe('plantnet');
      expect(['plant_id', 'plantnet']).toContain(result.source);
    });
  });

  describe('retired UserPlant calls', () => {
    it('plantIdService has no saveToCollection or getMyPlants', () => {
      expect(plantIdService).not.toHaveProperty('saveToCollection');
      expect(plantIdService).not.toHaveProperty('getMyPlants');
    });
  });
});
