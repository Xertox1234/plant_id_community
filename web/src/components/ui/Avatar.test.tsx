import { describe, it, expect } from 'vitest';
import { render, screen } from '@testing-library/react';
import Avatar from './Avatar';

describe('Avatar', () => {
  it('renders the image with alt text', () => {
    render(<Avatar src="/avatars/specimen-1.jpg" alt="Iris Delgado" />);
    expect(screen.getByRole('img', { name: 'Iris Delgado' })).toBeInTheDocument();
  });
  it('shows a presence dot when online', () => {
    const { container } = render(<Avatar src="/a.jpg" alt="x" presence />);
    expect(container.querySelector('[data-presence]')).not.toBeNull();
  });
  it('lazy-loads the image (audit F109; its box is fixed by size classes)', () => {
    const { container } = render(<Avatar src="/x.jpg" alt="" />);
    const img = container.querySelector('img');
    expect(img).toHaveAttribute('loading', 'lazy');
    expect(img).toHaveAttribute('decoding', 'async');
  });
  it('renders the lg size', () => {
    const { container } = render(<Avatar src="/x.jpg" alt="" size="lg" />);
    expect(container.querySelector('img')?.className).toContain('h-20');
  });
});
