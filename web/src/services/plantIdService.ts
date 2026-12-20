/**
 * Plant Identification Service
 *
 * Handles plant identification. Saving a result goes through myPlantsService.
 * Uses cookie-based JWT authentication with CSRF protection.
 */

import { getCsrfToken } from '../utils/csrf';
import type { PlantIdentificationResult } from '../types/plantId';
import { API_ORIGIN } from '@/config/api';

const API_VERSION = 'v1';

function extractErrorMessage(data: unknown): string | undefined {
  if (data === null || typeof data !== 'object') return undefined;
  const d = data as Record<string, unknown>;
  if (typeof d.message === 'string' && d.message) return d.message;
  if (typeof d.detail === 'string' && d.detail) return d.detail;
  if (typeof d.error === 'string' && d.error) return d.error;
  return undefined;
}

/**
 * Identify a plant from an uploaded image
 * Uses centralized CSRF utility (handles caching + meta tag/API fallback)
 */
async function identifyPlant(imageFile: File): Promise<PlantIdentificationResult> {
  const formData = new FormData();
  formData.append('image', imageFile);

  // Get CSRF token from centralized utility
  const csrfToken = await getCsrfToken();

  try {
    const response = await fetch(
      `${API_ORIGIN}/api/${API_VERSION}/plant-identification/identify/`,
      {
        method: 'POST',
        credentials: 'include', // Send HttpOnly cookies for authentication
        headers: {
          // CRITICAL: Include CSRF token for Django CSRF middleware
          ...(csrfToken && { 'X-CSRFToken': csrfToken }),
        },
        body: formData, // FormData sets Content-Type automatically
      }
    );

    if (!response.ok) {
      const errorData: unknown = await response.json().catch(() => null);
      throw new Error(
        extractErrorMessage(errorData) || 'Failed to identify plant. Please try again.'
      );
    }

    return response.json();
  } catch (error) {
    if (error instanceof Error && error.message) {
      throw error;
    }
    throw new Error('Failed to identify plant. Please try again.', { cause: error });
  }
}

export const plantIdService = {
  identifyPlant,
};
