import { describe, it, expect } from 'vitest';
import { fireEvent, render, screen } from '@testing-library/react';
import { MemoryRouter } from 'react-router-dom';
import PlantCard from './PlantCard';
import type { MyPlantCard } from '../../types/myPlants';

const plant: MyPlantCard = {
  uuid: 'p-1',
  common_name: 'Monstera',
  scientific_name: 'Monstera deliciosa',
  photo_url: 'https://example.test/monstera.webp',
  health: {
    status: 'fair',
    label: 'Needs attention',
    source: 'scan',
    summary: '',
    updated_at: null,
  },
  next_tasks: [],
  added_at: '2026-12-01T10:00:00Z',
};

const renderCard = (props: Partial<{ plant: MyPlantCard; open: boolean }> = {}) =>
  render(
    <MemoryRouter>
      <PlantCard plant={props.plant ?? plant} open={props.open ?? false} />
    </MemoryRouter>
  );

describe('PlantCard', () => {
  it('links to the plant with its name, scientific name and health', () => {
    renderCard();
    const link = screen.getByRole('link', { name: /Monstera/ });
    expect(link).toHaveAttribute('href', '/my-plants/p-1');
    expect(screen.getByText('Monstera deliciosa')).toBeInTheDocument();
    expect(screen.getByText('Needs attention')).toBeInTheDocument();
  });

  it('photo error falls back to the placeholder', () => {
    const { container } = renderCard();
    const img = container.querySelector('img');
    expect(img).not.toBeNull();
    fireEvent.error(img as HTMLImageElement);
    expect(container.querySelector('img')).toBeNull();
    expect(container.querySelector('[data-placeholder]')).not.toBeNull();
  });

  it('no photo shows the placeholder, never an <img>', () => {
    const { container } = renderCard({ plant: { ...plant, photo_url: null } });
    expect(container.querySelector('img')).toBeNull();
    expect(container.querySelector('[data-placeholder]')).not.toBeNull();
  });

  it('card carries the transition name only when not open', () => {
    const { container, unmount } = renderCard({ open: false });
    expect(container.querySelector('[data-vt-name="plant-p-1"]')).not.toBeNull();
    unmount();
    const open = renderCard({ open: true });
    expect(open.container.querySelector('[data-vt-name]')).toBeNull();
  });

  it('an empty health label reads Unknown', () => {
    renderCard({ plant: { ...plant, health: { ...plant.health, status: '', label: '' } } });
    expect(screen.getByText('Unknown')).toBeInTheDocument();
  });
});
