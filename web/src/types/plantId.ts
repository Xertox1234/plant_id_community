/**
 * Plant Identification Service Types
 */

/**
 * A single plant candidate inside `suggestions[]`.
 *
 * Split out from `PlantIdentificationResult` (todo 316) so the todo-313
 * crash class is closed structurally: suggestion items only ever carry
 * `probability`, never `confidence` — folding both shapes into one
 * interface let `suggestion.confidence.toFixed()` compile and then crash
 * on every real identification. `confidence` doesn't exist here, so that
 * mistake is a compile error again.
 */
export interface PlantSuggestion {
  plant_name: string;
  probability: number;
  common_names?: string[];
  description?: string;
  watering?: string;
  propagation_methods?: string;
  care_instructions?: {
    watering?: string;
    propagation?: string;
    [key: string]: unknown;
  };
  source: string;
  image_url?: string;
  scientific_name?: string;
  similar_images?: Array<{ url: string }>;
}

/**
 * Plant identification result from API
 */
export interface PlantIdentificationResult {
  plant_name: string;
  confidence: number;
  common_names?: string[];
  description?: string;
  watering?: string;
  propagation_methods?: string;
  /**
   * Always `null` from the identify endpoint for now (todo 662): no provider
   * returns plant-specific care, so there is nothing to show. It used to be one
   * fixed set of placeholder strings for every plant; do not render it as
   * this plant's care if a value ever appears without a real source.
   */
  care_instructions?: {
    watering?: string;
    propagation?: string;
    [key: string]: unknown;
  } | null;
  source: string;
  image_url?: string;
  // Properties for compatibility with IdentificationResults component
  scientific_name?: string;
  suggestions?: PlantSuggestion[];
  disease_suggestions?: Array<{
    name: string;
    probability: number;
    description?: string;
  }>;
}
