/**
 * StreamFieldRenderer Tests
 *
 * Tests for Wagtail StreamField block rendering component.
 * Priority: Phase 1 - Critical security component (XSS protection).
 */

import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { describe, it, expect } from 'vitest';
import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router-dom';
import StreamFieldRenderer from './StreamFieldRenderer';
import type { PlantSpotlightBlockValue, PostQuoteBlockValue, StreamFieldBlock } from '@/types/blog';

describe('StreamFieldRenderer', () => {
  describe('Block anchors (todo 289 / M13)', () => {
    const blocks: StreamFieldBlock[] = [
      { id: 'a', type: 'heading', value: 'Watering' },
      { id: 'b', type: 'paragraph', value: '<p>Less often than you think.</p>' },
    ];

    it('emits block-N ids only when anchorPrefix is given', () => {
      // A RAG citation lands on `#block-<raw_data index>` (the only key present
      // on every page — headings carry no ids and programmatic content has no
      // block uuids). Opt-in per renderer: a thread page mounts one renderer per
      // post, so unconditional ids would collide.
      const { container, unmount } = render(
        <StreamFieldRenderer blocks={blocks} anchorPrefix="block" />
      );
      expect(container.querySelector('#block-0')).toHaveTextContent('Watering');
      expect(container.querySelector('#block-1')).toHaveTextContent('Less often than you think.');
      unmount();

      const plain = render(<StreamFieldRenderer blocks={blocks} />);
      expect(plain.container.querySelector('[id^="block-"]')).toBeNull();
    });
  });

  describe('Basic Rendering', () => {
    it('renders null when blocks array is empty', () => {
      const { container } = render(<StreamFieldRenderer blocks={[]} />);
      expect(container.firstChild).toBeNull();
    });

    it('renders null when blocks is null', () => {
      const { container } = render(<StreamFieldRenderer blocks={null} />);
      expect(container.firstChild).toBeNull();
    });

    it('renders multiple blocks', () => {
      const blocks: StreamFieldBlock[] = [
        { id: '1', type: 'heading', value: 'Heading 1' },
        { id: '2', type: 'heading', value: 'Heading 2' },
      ];

      render(<StreamFieldRenderer blocks={blocks} />);

      expect(screen.getByText('Heading 1')).toBeInTheDocument();
      expect(screen.getByText('Heading 2')).toBeInTheDocument();
    });
  });

  describe('Block Types', () => {
    it('renders heading block', () => {
      const blocks: StreamFieldBlock[] = [{ id: '1', type: 'heading', value: 'Test Heading' }];
      render(<StreamFieldRenderer blocks={blocks} />);

      const heading = screen.getByText('Test Heading');
      expect(heading).toBeInTheDocument();
      expect(heading.tagName).toBe('H2');
    });

    it('renders paragraph block with sanitized HTML', async () => {
      const blocks: StreamFieldBlock[] = [
        { id: '1', type: 'paragraph', value: '<p>Safe paragraph text</p>' },
      ];
      render(<StreamFieldRenderer blocks={blocks} />);

      await waitFor(() => {
        expect(screen.getByText('Safe paragraph text')).toBeInTheDocument();
      });
    });

    it('renders an embed block as a sandboxed iframe on the server-derived player URL, never provider HTML (todo 344)', () => {
      const { container } = render(
        <StreamFieldRenderer
          blocks={[
            {
              type: 'embed',
              id: 'e1',
              value: {
                url: 'https://youtu.be/dQw4w9WgXcQ',
                provider_name: 'YouTube',
                title: 'Repotting a monstera',
                thumbnail_url: 'https://i.ytimg.com/t.jpg',
                embed_url: 'https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ',
              },
            },
          ]}
        />
      );
      const frame = container.querySelector('iframe');
      expect(frame).toHaveAttribute('src', 'https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ');
      expect(frame).toHaveAttribute('title', 'Repotting a monstera');
      expect(frame?.getAttribute('sandbox')).toContain('allow-scripts');
      expect(frame).toHaveAttribute('referrerpolicy', 'strict-origin-when-cross-origin');
    });

    it('renders an embed without a player URL as a thumbnail link card that opens the original link', () => {
      render(
        <StreamFieldRenderer
          blocks={[
            {
              type: 'embed',
              id: 'e2',
              value: {
                url: 'https://vimeo.com/148751763',
                provider_name: 'Vimeo',
                title: '',
                thumbnail_url: 'https://i.vimeocdn.com/t.jpg',
                embed_url: null,
              },
            },
          ]}
        />
      );
      const link = screen.getByRole('link', { name: /^https:\/\/vimeo\.com\/…/ });
      expect(link).toHaveAttribute('href', 'https://vimeo.com/148751763');
      expect(link).toHaveAttribute('rel', 'noopener noreferrer');
      expect(screen.getByText('Watch on Vimeo')).toBeInTheDocument();
      expect(document.querySelector('iframe')).toBeNull();
    });

    // Todo 518 (owner decision 2026-10-02): an untitled video's full card is
    // named by its SHORT address, the name its compact row uses, never the
    // full URL a screen reader would spell out.
    it('titles an untitled player by its short address (todo 518)', () => {
      const { container } = render(
        <StreamFieldRenderer
          blocks={[
            {
              type: 'embed',
              id: 'e3',
              value: {
                url: 'https://youtu.be/dQw4w9WgXcQ?t=42',
                provider_name: 'YouTube',
                title: '',
                thumbnail_url: '',
                embed_url: 'https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ',
              },
            },
          ]}
        />
      );
      expect(container.querySelector('iframe')).toHaveAttribute('title', 'https://youtu.be/…');
    });

    it('names an untitled fallback card by its short address, still opening the full URL (todo 518)', () => {
      render(
        <StreamFieldRenderer
          blocks={[
            {
              type: 'embed',
              id: 'e4',
              value: {
                url: 'https://vimeo.com/148751763',
                provider_name: '',
                title: '',
                thumbnail_url: '',
                embed_url: null,
              },
            },
          ]}
        />
      );
      const link = screen.getByRole('link', { name: /^https:\/\/vimeo\.com\/…/ });
      expect(link).toHaveTextContent('https://vimeo.com/…');
      expect(link).not.toHaveTextContent('148751763');
      expect(link).toHaveAttribute('href', 'https://vimeo.com/148751763');
    });

    // Todo 563, finding 1 (owner decision 2026-10-11): two untitled videos on
    // one host would share a short address, so a frame list could not tell
    // them apart. Within one body, colliding names each carry an ordinal.
    it('numbers untitled players that would share a name in one body (todo 563)', () => {
      const player = (id: string, url: string) => ({
        type: 'embed' as const,
        id,
        value: {
          url,
          provider_name: 'YouTube',
          title: '',
          thumbnail_url: '',
          embed_url: 'https://www.youtube-nocookie.com/embed/x',
        },
      });
      const { container } = render(
        <StreamFieldRenderer
          blocks={[
            player('p1', 'https://youtu.be/one'),
            { type: 'paragraph', id: 'p', value: '<p>and</p>' },
            player('p2', 'https://youtu.be/two'),
            player('p3', 'https://youtu.be/three'),
          ]}
        />
      );
      // p2 starts a run, so p3 is a compact row: its name carries the ordinal too.
      expect(
        Array.from(container.querySelectorAll('iframe')).map((f) => f.getAttribute('title'))
      ).toEqual(['https://youtu.be/… (1)', 'https://youtu.be/… (2)']);
      expect(
        screen.getByRole('button', { name: 'https://youtu.be/… (3), YouTube' })
      ).toBeInTheDocument();
    });

    it("keeps the expanded row's player on its numbered name (todo 563)", async () => {
      const player = (id: string, url: string) => ({
        type: 'embed' as const,
        id,
        value: {
          url,
          provider_name: 'YouTube',
          title: '',
          thumbnail_url: '',
          embed_url: 'https://www.youtube-nocookie.com/embed/x',
        },
      });
      const { container } = render(
        <StreamFieldRenderer
          blocks={[player('a', 'https://youtu.be/one'), player('b', 'https://youtu.be/two')]}
        />
      );
      await userEvent.click(
        screen.getByRole('button', { name: 'https://youtu.be/… (2), YouTube' })
      );
      expect(
        Array.from(container.querySelectorAll('iframe')).map((f) => f.getAttribute('title'))
      ).toEqual(['https://youtu.be/… (1)', 'https://youtu.be/… (2)']);
    });

    // Todo 563, finding 2 (owner decision 2026-10-10): an untitled fallback
    // card shows only the short address, so the full URL is its hover title,
    // and the new-tab hint is its description so that title is never spoken.
    it('gives an untitled fallback card the full URL on hover, never spoken (todo 563)', () => {
      render(
        <StreamFieldRenderer
          blocks={[
            {
              type: 'embed',
              id: 'e5',
              value: {
                url: 'https://vimeo.com/148751763',
                provider_name: '',
                title: '',
                thumbnail_url: '',
                embed_url: null,
              },
            },
          ]}
        />
      );
      const link = screen.getByRole('link');
      expect(link).toHaveAttribute('title', 'https://vimeo.com/148751763');
      expect(link).toHaveAccessibleName(/^https:\/\/vimeo\.com\/…\s*Open link$/);
      expect(link).toHaveAccessibleDescription('Opens in a new tab');
    });

    // Todo 592, finding 5 (owner decision 2026-10-11): web adopts mobile's
    // gate (`linkPreviewShortAddress(url) != null`), so only an http(s) URL
    // gets the full-address affordance. A mailto: or relative URL still links,
    // but gets no hover title and no new-tab description, as on mobile.
    it.each([
      ['a mailto: URL', 'mailto:someone@example.com'],
      ['a relative URL', '/forum/topics/12'],
    ])(
      'gives an untitled fallback card for %s no full-address affordance (todo 592)',
      (_label, url) => {
        render(
          <StreamFieldRenderer
            blocks={[
              {
                type: 'embed',
                id: 'e7',
                value: { url, provider_name: '', title: '', thumbnail_url: '', embed_url: null },
              },
            ]}
          />
        );
        const link = screen.getByRole('link');
        expect(link).toHaveAttribute('href', url);
        expect(link).not.toHaveAttribute('title');
        expect(link).not.toHaveAttribute('aria-describedby');
        expect(screen.queryByText('Opens in a new tab')).toBeNull();
      }
    );

    it('leaves a titled fallback card as it was: no hover URL (todo 563)', () => {
      render(
        <StreamFieldRenderer
          blocks={[
            {
              type: 'embed',
              id: 'e6',
              value: {
                url: 'https://vimeo.com/148751763',
                provider_name: 'Vimeo',
                title: 'Repotting',
                thumbnail_url: '',
                embed_url: null,
              },
            },
          ]}
        />
      );
      const link = screen.getByRole('link');
      expect(link).not.toHaveAttribute('title');
      expect(link).toHaveAccessibleName(/^Repotting\s*Watch on Vimeo$/);
    });

    it('renders image block as an <img> with the rendition url and alt', () => {
      const blocks: StreamFieldBlock[] = [
        {
          id: '1',
          type: 'image',
          value: { id: 7, url: 'https://cdn.example/img.jpg', alt: 'a seedling' },
        },
      ];
      render(<StreamFieldRenderer blocks={blocks} />);

      const img = screen.getByRole('img', { name: 'a seedling' });
      expect(img).toHaveAttribute('src', 'https://cdn.example/img.jpg');
    });

    it('lazy-loads sized post images and reserves their box (audit F109)', () => {
      // A long thread used to fetch every photo up front, and with no
      // width/height each one reflowed the page as it arrived.
      const blocks: StreamFieldBlock[] = [1, 2, 3].map((n) => ({
        id: String(n),
        type: 'image',
        value: { id: n, url: `https://cdn.example/p${n}.jpg`, alt: '', width: 1200, height: 800 },
      }));
      const { container } = render(<StreamFieldRenderer blocks={blocks} />);

      const imgs = [...container.querySelectorAll('img')];
      expect(imgs).toHaveLength(3);
      const lazy = imgs.filter(
        (img) =>
          img.getAttribute('loading') === 'lazy' &&
          img.getAttribute('decoding') === 'async' &&
          img.getAttribute('width') === '1200' &&
          img.getAttribute('height') === '800'
      );
      expect(lazy).toHaveLength(3);
    });

    it('keeps an image with no dimensions eager (lazy without a box reflows, F109)', () => {
      const blocks: StreamFieldBlock[] = [
        { id: '1', type: 'image', value: { id: 1, url: 'https://cdn.example/old.jpg', alt: '' } },
      ];
      const { container } = render(<StreamFieldRenderer blocks={blocks} />);

      const img = container.querySelector('img');
      expect(img).not.toHaveAttribute('loading');
      expect(img).not.toHaveAttribute('width');
      expect(img).not.toHaveAttribute('height');
    });

    it('renders alt="" for a decorative block even when alt text is present (todo 357)', () => {
      // `decorative` is the author saying "skip this", which outranks any alt
      // still sitting on the block. The server already blanks alt for a
      // decorative block, so this is the belt-and-braces half — it matters for
      // a body written before the ImageBlock migration, where alt came from the
      // image row rather than the usage.
      const blocks: StreamFieldBlock[] = [
        {
          id: '1',
          type: 'image',
          value: {
            id: 7,
            url: 'https://cdn.example/leaf.jpg',
            alt: 'left over from the image row',
            decorative: true,
          },
        },
      ];
      render(<StreamFieldRenderer blocks={blocks} />);

      const img = document.querySelector('img[src="https://cdn.example/leaf.jpg"]');
      expect(img).toHaveAttribute('alt', '');
      // alt="" removes it from the accessibility tree entirely, which is the
      // whole point of marking it decorative.
      expect(screen.queryByRole('img', { name: /left over/ })).not.toBeInTheDocument();
    });

    it('renders the AUTHORED alt on a post image, and an empty alt stays empty (M7)', () => {
      // Two halves of the same contract. The backend now serves
      // Image.description (what the author typed) and deliberately does NOT
      // fall back to the filename, so an image with no description arrives as
      // alt: "". The renderer must pass that through untouched — a "helpful"
      // fallback here (filename, "image", the post title) would re-introduce
      // exactly the noise M7 removed for screen-reader users.
      const blocks: StreamFieldBlock[] = [
        {
          id: '1',
          type: 'image',
          value: {
            id: 7,
            url: 'https://cdn.example/IMG_2481.jpg',
            alt: 'A monstera leaf with brown edges',
          },
        },
        {
          id: '2',
          type: 'image',
          value: { id: 8, url: 'https://cdn.example/IMG_2482.jpg', alt: '' },
        },
      ];
      render(<StreamFieldRenderer blocks={blocks} />);

      expect(screen.getByRole('img', { name: 'A monstera leaf with brown edges' })).toHaveAttribute(
        'src',
        'https://cdn.example/IMG_2481.jpg'
      );

      // A decorative image is alt="" — presentational to a screen reader, and
      // therefore absent from the accessibility tree entirely.
      const decorative = document.querySelector('img[src="https://cdn.example/IMG_2482.jpg"]');
      expect(decorative).toHaveAttribute('alt', '');
      expect(screen.queryByRole('img', { name: /IMG_2482/ })).not.toBeInTheDocument();
    });

    it('renders quote block with string value', () => {
      const blocks: StreamFieldBlock[] = [{ id: '1', type: 'quote', value: 'Test quote text' }];
      render(<StreamFieldRenderer blocks={blocks} />);

      expect(screen.getByText('Test quote text')).toBeInTheDocument();
    });

    it('renders quote block with object value and attribution', () => {
      const blocks: StreamFieldBlock[] = [
        {
          id: '1',
          type: 'quote',
          value: {
            quote: 'Test quote',
            attribution: 'Author Name',
          },
        },
      ];

      render(<StreamFieldRenderer blocks={blocks} />);

      expect(screen.getByText('Test quote')).toBeInTheDocument();
      expect(screen.getByText('— Author Name')).toBeInTheDocument();
    });

    it('renders quote block with canonical quote_text field', async () => {
      const blocks: StreamFieldBlock[] = [
        {
          id: '1',
          type: 'quote',
          value: {
            quote_text: '<p>Canonical quote</p>',
            attribution: 'Backend Author',
          },
        },
      ];

      render(<StreamFieldRenderer blocks={blocks} />);

      await waitFor(() => {
        expect(screen.getByText('Canonical quote')).toBeInTheDocument();
      });
      expect(screen.getByText('— Backend Author')).toBeInTheDocument();
    });

    it('renders code block', () => {
      const blocks: StreamFieldBlock[] = [
        {
          id: '1',
          type: 'code',
          value: {
            code: 'console.log("test");',
            language: 'javascript',
          },
        },
      ];

      render(<StreamFieldRenderer blocks={blocks} />);

      const codeElement = screen.getByText('console.log("test");');
      expect(codeElement).toBeInTheDocument();
      expect(codeElement.className).toContain('language-javascript');
    });

    it('renders plant_spotlight block with all fields', async () => {
      const blocks: StreamFieldBlock[] = [
        {
          id: '1',
          type: 'plant_spotlight',
          value: {
            heading: 'Monstera Deliciosa',
            description: '<p>A beautiful tropical plant</p>',
            image: {
              id: 1,
              url: 'https://example.com/monstera.jpg',
            },
            care_level: 'Easy',
          },
        },
      ];

      render(<StreamFieldRenderer blocks={blocks} />);

      expect(screen.getByText(/Monstera Deliciosa/)).toBeInTheDocument();
      expect(screen.getByText('Care Level: Easy')).toBeInTheDocument();

      await waitFor(() => {
        expect(screen.getByText('A beautiful tropical plant')).toBeInTheDocument();
      });
    });

    it('renders plant_spotlight block with canonical backend fields', async () => {
      const blocks: StreamFieldBlock[] = [
        {
          id: '1',
          type: 'plant_spotlight',
          value: {
            plant_name: 'Pothos',
            scientific_name: 'Epipremnum aureum',
            description: '<p>Hardy trailing plant</p>',
            image: {
              id: 2,
              url: 'https://example.com/pothos.jpg',
              alt: 'Golden pothos',
            },
            care_difficulty: 'moderate',
          },
        },
      ];

      render(<StreamFieldRenderer blocks={blocks} />);

      expect(screen.getByText(/Pothos/)).toBeInTheDocument();
      expect(screen.getByText('Epipremnum aureum')).toBeInTheDocument();
      expect(screen.getByText('Care Difficulty: Moderate')).toBeInTheDocument();
      expect(screen.getByAltText('Golden pothos')).toHaveAttribute(
        'src',
        'https://example.com/pothos.jpg'
      );

      await waitFor(() => {
        expect(screen.getByText('Hardy trailing plant')).toBeInTheDocument();
      });
    });

    it('renders call_to_action block', () => {
      const blocks: StreamFieldBlock[] = [
        {
          id: '1',
          type: 'call_to_action',
          value: {
            heading: 'Join Us!',
            description: 'Become a member today',
            button_text: 'Sign Up',
            button_url: '/signup',
          },
        },
      ];

      render(<StreamFieldRenderer blocks={blocks} />);

      expect(screen.getByText('Join Us!')).toBeInTheDocument();
      expect(screen.getByText('Become a member today')).toBeInTheDocument();

      const button = screen.getByText('Sign Up');
      expect(button).toBeInTheDocument();
      expect(button.closest('a')).toHaveAttribute('href', '/signup');
    });

    it('renders call_to_action block with canonical backend fields', async () => {
      const blocks: StreamFieldBlock[] = [
        {
          id: '1',
          type: 'call_to_action',
          value: {
            cta_title: 'Start Plant Care',
            cta_description: '<p>Track your garden today</p>',
            button_text: 'Open Planner',
            button_url: '/planner',
            button_style: 'secondary',
          },
        },
      ];

      render(<StreamFieldRenderer blocks={blocks} />);

      expect(screen.getByText('Start Plant Care')).toBeInTheDocument();
      await waitFor(() => {
        expect(screen.getByText('Track your garden today')).toBeInTheDocument();
      });
      expect(screen.getByText('Open Planner').closest('a')).toHaveAttribute('href', '/planner');
    });

    it('does not render an empty call_to_action link when button text is missing', () => {
      const blocks: StreamFieldBlock[] = [
        {
          id: '1',
          type: 'call_to_action',
          value: {
            cta_title: 'Informational CTA',
            cta_description: 'No action required',
            button_url: '/unused',
          },
        },
      ];

      const { container } = render(<StreamFieldRenderer blocks={blocks} />);

      expect(screen.getByText('Informational CTA')).toBeInTheDocument();
      expect(container.querySelector('a')).not.toBeInTheDocument();
    });

    // Removed tests for list and embed blocks (blocks no longer supported - TODO #033)

    it('renders unsupported block type with warning', () => {
      // Deliberately an out-of-union type to exercise the default/fallback path
      // for unknown backend blocks.
      const blocks: StreamFieldBlock[] = [
        {
          id: '1',
          type: 'unknown_block_type',
          value: 'Some value',
        },
      ] as unknown as StreamFieldBlock[];

      render(<StreamFieldRenderer blocks={blocks} />);

      expect(screen.getByText('Unsupported block type')).toBeInTheDocument();
      expect(screen.getByText('unknown_block_type')).toBeInTheDocument();
    });
  });

  describe('plant_spotlight photo credit (todo 376)', () => {
    const CREDIT = 'Photo by Jane Doe on Unsplash';
    const CREDIT_URL =
      'https://unsplash.com/@janedoe?utm_source=plant_community&utm_medium=referral';
    const UNSPLASH_URL = 'https://unsplash.com/?utm_source=plant_community&utm_medium=referral';
    const PEXELS_CREDIT = 'Photo by Sam Roe from Pexels';
    const PEXELS_URL = 'https://www.pexels.com/@samroe';
    // What the API sends for an Unsplash credit (todo 442): the split lead and
    // Unsplash's UTM link are derived server-side, never from the text here.
    const UNSPLASH_CREDIT: Partial<PlantSpotlightBlockValue> = {
      image_credit: CREDIT,
      credit_lead: 'Photo by Jane Doe',
      unsplash_href: UNSPLASH_URL,
    };

    function spotlight(extra: Partial<PlantSpotlightBlockValue>): StreamFieldBlock[] {
      return [
        {
          id: '1',
          type: 'plant_spotlight',
          value: {
            plant_name: 'Monstera',
            description: '<p>A climbing aroid</p>',
            image: { id: 3, url: 'https://example.com/monstera.jpg', alt: 'Monstera leaf' },
            ...extra,
          },
        },
      ];
    }

    it('renders the credit under the image as a safe external link', () => {
      render(
        <StreamFieldRenderer
          blocks={spotlight({ image_credit: PEXELS_CREDIT, image_credit_url: PEXELS_URL })}
        />
      );

      const link = screen.getByRole('link', { name: PEXELS_CREDIT });
      expect(link).toHaveAttribute('href', PEXELS_URL);
      expect(link).toHaveAttribute('target', '_blank');
      expect(link).toHaveAttribute('rel', 'noopener noreferrer');
      // The credit belongs to the image: it is the image's figure caption.
      expect(link.closest('figure')).toContainElement(screen.getByAltText('Monstera leaf'));
    });

    it('renders the credit as plain text when there is no link', () => {
      render(<StreamFieldRenderer blocks={spotlight({ image_credit: PEXELS_CREDIT })} />);

      expect(screen.getByText(PEXELS_CREDIT)).toBeInTheDocument();
      expect(screen.queryByRole('link')).not.toBeInTheDocument();
    });

    it('never renders a javascript: credit URL as a link', () => {
      render(
        <StreamFieldRenderer
          blocks={spotlight({
            image_credit: PEXELS_CREDIT,
            image_credit_url: 'javascript:alert(1)',
          })}
        />
      );

      expect(screen.getByText(PEXELS_CREDIT)).toBeInTheDocument();
      expect(screen.queryByRole('link')).not.toBeInTheDocument();
      expect(document.querySelector('a[href^="javascript"]')).toBeNull();
    });

    it('links the photographer AND Unsplash for an Unsplash credit (todo 438)', () => {
      const { container } = render(
        <StreamFieldRenderer
          blocks={spotlight({ ...UNSPLASH_CREDIT, image_credit_url: CREDIT_URL })}
        />
      );

      const photographer = screen.getByRole('link', { name: 'Photo by Jane Doe' });
      expect(photographer).toHaveAttribute('href', CREDIT_URL);
      const unsplash = screen.getByRole('link', { name: 'Unsplash' });
      expect(unsplash).toHaveAttribute('href', UNSPLASH_URL);
      expect(unsplash).toHaveAttribute('target', '_blank');
      expect(unsplash).toHaveAttribute('rel', 'noopener noreferrer');
      expect(container.querySelector('figcaption')).toHaveTextContent(CREDIT);
    });

    it('still links Unsplash when the photographer link is missing or unsafe', () => {
      for (const url of [null, 'javascript:alert(1)']) {
        const { container, unmount } = render(
          <StreamFieldRenderer blocks={spotlight({ ...UNSPLASH_CREDIT, image_credit_url: url })} />
        );

        const links = screen.getAllByRole('link');
        expect(links).toHaveLength(1);
        expect(links[0]).toHaveAttribute('href', UNSPLASH_URL);
        expect(container.querySelector('figcaption')).toHaveTextContent(CREDIT);
        expect(document.querySelector('a[href^="javascript"]')).toBeNull();
        unmount();
      }
    });

    it('renders an Unsplash credit as one link when the API sends no link parts (todo 442)', () => {
      // The split and Unsplash's UTM link are the API's `credit_lead` /
      // `unsplash_href`, never re-derived from the credit text: a payload
      // cached before the fields existed shows the whole credit as the
      // photographer's link.
      const { container } = render(
        <StreamFieldRenderer
          blocks={spotlight({ image_credit: CREDIT, image_credit_url: CREDIT_URL })}
        />
      );

      const links = screen.getAllByRole('link');
      expect(links).toHaveLength(1);
      expect(links[0]).toHaveAttribute('href', CREDIT_URL);
      expect(links[0]).toHaveTextContent(CREDIT);
      expect(container.querySelector('figcaption')).toHaveTextContent(CREDIT);
    });

    it('never links an unsafe unsplash_href', () => {
      render(
        <StreamFieldRenderer
          blocks={spotlight({
            ...UNSPLASH_CREDIT,
            unsplash_href: 'javascript:alert(1)',
            image_credit_url: CREDIT_URL,
          })}
        />
      );

      const links = screen.getAllByRole('link');
      expect(links).toHaveLength(1);
      expect(links[0]).toHaveAttribute('href', CREDIT_URL);
      expect(document.querySelector('a[href^="javascript"]')).toBeNull();
    });

    it('renders no credit when the block has none (pre-credit payloads)', () => {
      const { container } = render(
        <StreamFieldRenderer blocks={spotlight({ image_credit: null, image_credit_url: null })} />
      );

      expect(screen.getByAltText('Monstera leaf')).toBeInTheDocument();
      expect(container.querySelector('figcaption')).toBeNull();
    });

    it('drops the credit with the image when the image is gone', () => {
      render(
        <StreamFieldRenderer
          blocks={spotlight({ image: null, image_credit: CREDIT, image_credit_url: CREDIT_URL })}
        />
      );

      expect(screen.queryByText(/Photo by Jane Doe/)).not.toBeInTheDocument();
      expect(screen.queryByRole('link')).not.toBeInTheDocument();
    });
  });

  describe('XSS Protection', () => {
    it('sanitizes malicious script tags in paragraph blocks', async () => {
      const blocks: StreamFieldBlock[] = [
        {
          id: '1',
          type: 'paragraph',
          value: '<p>Safe text</p><script>alert("XSS")</script>',
        },
      ];

      render(<StreamFieldRenderer blocks={blocks} />);

      await waitFor(() => {
        expect(screen.getByText('Safe text')).toBeInTheDocument();
      });

      // Script should be removed
      expect(screen.queryByText(/alert.*XSS/)).not.toBeInTheDocument();
    });

    it('neutralizes script/onerror payloads in string-shaped quote blocks', async () => {
      // Audit 2026-07-11 M32: quote blocks arrive VERBATIM from the backend
      // (plain-text-by-contract; only paragraphs are nh3-cleaned server-side)
      // and are reachable via direct API POST — the renderer's `<`-heuristic
      // DOMPurify path is the only defense and was previously untested.
      const blocks: StreamFieldBlock[] = [
        {
          id: 'q1',
          type: 'quote',
          value: '<script>alert(1)</script><img src="x" onerror="alert(2)">quoted text',
        },
      ];

      const { container } = render(<StreamFieldRenderer blocks={blocks} />);

      await waitFor(() => {
        expect(screen.getByText(/quoted text/)).toBeInTheDocument();
      });
      expect(container.querySelector('script')).toBeNull();
      expect(container.querySelector('[onerror]')).toBeNull();
    });

    it('renders heading and code payloads as inert escaped text', () => {
      // Heading/code render as plain JSX children — React escapes them; pin it.
      const blocks: StreamFieldBlock[] = [
        { id: 'h1', type: 'heading', value: '<img src=x onerror=alert(4)>' },
        {
          id: 'c1',
          type: 'code',
          value: { language: 'html', code: '<script>alert(5)</script>' },
        },
      ];

      const { container } = render(<StreamFieldRenderer blocks={blocks} />);

      expect(container.querySelector('script')).toBeNull();
      expect(container.querySelector('[onerror]')).toBeNull();
      // The literal payload text is displayed (escaped), not executed.
      expect(container.textContent).toContain('<img src=x onerror=alert(4)>');
      expect(container.textContent).toContain('<script>alert(5)</script>');
    });

    it('sanitizes malicious onclick attributes', async () => {
      const blocks: StreamFieldBlock[] = [
        {
          id: '1',
          type: 'paragraph',
          value: '<p onclick="alert(\'XSS\')">Click me</p>',
        },
      ];

      const { container } = render(<StreamFieldRenderer blocks={blocks} />);

      await waitFor(() => {
        const paragraph = container.querySelector('p');
        expect(paragraph).not.toHaveAttribute('onclick');
      });
    });

    it('sanitizes malicious iframe tags in paragraph', async () => {
      const blocks: StreamFieldBlock[] = [
        {
          id: '1',
          type: 'paragraph',
          value: '<p>Text</p><iframe src="javascript:alert(\'XSS\')"></iframe>',
        },
      ];

      render(<StreamFieldRenderer blocks={blocks} />);

      await waitFor(() => {
        expect(screen.getByText('Text')).toBeInTheDocument();
      });

      // Iframe should be removed or sanitized
      const iframes = document.querySelectorAll('iframe');
      iframes.forEach((iframe) => {
        expect(iframe.src).not.toContain('javascript:');
      });
    });

    it('sanitizes XSS in plant_spotlight description', async () => {
      const blocks: StreamFieldBlock[] = [
        {
          id: '1',
          type: 'plant_spotlight',
          value: {
            heading: 'Test Plant',
            description: '<script>alert("XSS")</script><p>Safe description</p>',
          },
        },
      ];

      render(<StreamFieldRenderer blocks={blocks} />);

      await waitFor(() => {
        expect(screen.getByText('Safe description')).toBeInTheDocument();
      });

      expect(screen.queryByText(/alert.*XSS/)).not.toBeInTheDocument();
    });

    it('allows safe HTML tags in paragraph', async () => {
      const blocks: StreamFieldBlock[] = [
        {
          id: '1',
          type: 'paragraph',
          value: '<p><strong>Bold</strong> and <em>italic</em> text</p>',
        },
      ];

      render(<StreamFieldRenderer blocks={blocks} />);

      await waitFor(() => {
        expect(screen.getByText('Bold')).toBeInTheDocument();
        expect(screen.getByText('italic')).toBeInTheDocument();
      });
    });

    it('preserves safe embedded images in paragraph StreamField rich text', async () => {
      const blocks: StreamFieldBlock[] = [
        {
          id: '1',
          type: 'paragraph',
          value:
            '<p>Plant photo</p><img src="https://example.com/plant.jpg" alt="Healthy plant" title="Plant" />',
        },
      ];

      render(<StreamFieldRenderer blocks={blocks} />);

      await waitFor(() => {
        expect(screen.getByAltText('Healthy plant')).toHaveAttribute(
          'src',
          'https://example.com/plant.jpg'
        );
      });
    });

    it('sanitizes unsafe embedded image URLs in paragraph StreamField rich text', async () => {
      const blocks: StreamFieldBlock[] = [
        {
          id: '1',
          type: 'paragraph',
          value: '<p>Plant photo</p><img src="javascript:alert(1)" alt="Unsafe plant" />',
        },
      ];

      render(<StreamFieldRenderer blocks={blocks} />);

      await waitFor(() => {
        const image = screen.getByAltText('Unsafe plant');
        expect(image).not.toHaveAttribute('src', expect.stringContaining('javascript:'));
      });
    });
  });

  describe('Edge Cases', () => {
    // Removed tests for image and list blocks (no longer supported - TODO #033)

    it('handles quote with only attribution', () => {
      const blocks: StreamFieldBlock[] = [
        {
          id: '1',
          type: 'quote',
          value: {
            attribution: 'Author Only',
          },
        },
      ];

      render(<StreamFieldRenderer blocks={blocks} />);

      expect(screen.getByText('— Author Only')).toBeInTheDocument();
    });

    it('handles blocks without IDs (uses index as key)', () => {
      const blocks: StreamFieldBlock[] = [
        { type: 'heading', value: 'Heading 1' },
        { type: 'heading', value: 'Heading 2' },
      ];

      render(<StreamFieldRenderer blocks={blocks} />);

      expect(screen.getByText('Heading 1')).toBeInTheDocument();
      expect(screen.getByText('Heading 2')).toBeInTheDocument();
    });

    it('handles code block without language', () => {
      const blocks: StreamFieldBlock[] = [
        {
          id: '1',
          type: 'code',
          value: {
            code: 'plain text code',
          },
        },
      ];

      render(<StreamFieldRenderer blocks={blocks} />);

      const codeElement = screen.getByText('plain text code');
      expect(codeElement.className).toContain('language-text');
    });

    // Removed test for embed block (no longer supported - TODO #033)
  });

  describe('Paragraph rich text (todo 450)', () => {
    const listBody = '<ul><li>Water</li><li>Light</li></ul><ol><li>Pot</li><li>Feed</li></ol>';

    it.each([
      ['forum post', { mentionHighlight: true }],
      ['blog article', { variant: 'article' as const }],
    ])("wraps a %s paragraph's lists in .rich-text", (_label, props) => {
      // jsdom never loads index.css, so this pins only the wrapper; the
      // index.css test below pins that .rich-text restores the markers.
      const { container } = render(
        <StreamFieldRenderer blocks={[{ type: 'paragraph', value: listBody }]} {...props} />
      );
      const ul = container.querySelector('.rich-text > ul');
      const ol = container.querySelector('.rich-text > ol');
      expect(ul?.querySelectorAll('li')).toHaveLength(2);
      expect(ol?.querySelectorAll('li')).toHaveLength(2);
    });

    // Todo 564, finding 2: the markers come from CSS jsdom never applies, so
    // pin the rules themselves.
    it('restores list markers in index.css: disc for ul, decimal for ol', () => {
      const css = readFileSync(join(__dirname, '..', 'index.css'), 'utf8');
      // Every declaration block whose selector list names `selector`.
      const rule = (selector: string) =>
        Array.from(css.matchAll(/([^{}]+)\{([^}]*)\}/g))
          .filter(([, selectors]) => selectors.split(',').some((sel) => sel.trim() === selector))
          .map(([, , body]) => body)
          .join('\n');
      expect(rule('.rich-text ul')).toMatch(/list-style(-type)?:\s*disc\b/);
      expect(rule('.rich-text ol')).toMatch(/list-style(-type)?:\s*decimal\b/);
    });

    it('carries no typography-plugin class, which never compiled', () => {
      const { container } = render(
        <StreamFieldRenderer blocks={[{ type: 'paragraph', value: listBody }]} />
      );
      const classes = Array.from(container.querySelectorAll('[class]')).flatMap((el) =>
        Array.from(el.classList)
      );
      // Todo 564, findings 3 and 5: anchor the absence check on what IS
      // rendered, so an empty render cannot pass it.
      expect(classes).toContain('rich-text');
      expect(container.querySelector('.rich-text > ul')).not.toBeNull();
      expect(classes.filter((c) => /^prose(-|$)/.test(c))).toEqual([]);
    });
  });

  describe('Mention highlighting', () => {
    it('styles mentions in paragraphs when mentionHighlight is set', () => {
      const { container } = render(
        <StreamFieldRenderer
          blocks={[{ type: 'paragraph', value: '<p>Thanks @bob_botanist!</p>' }]}
          mentionHighlight
        />
      );
      const span = container.querySelector('span.text-primary.font-medium');
      expect(span?.textContent).toBe('@bob_botanist');
    });
  });

  describe('Forum allowlist tightening (M32)', () => {
    it('keeps forum-allowed marks but strips headings/img in forum paragraphs', () => {
      const { container } = render(
        <StreamFieldRenderer
          blocks={[
            {
              type: 'paragraph',
              value:
                '<h1>Big</h1><strong>bold</strong> <a href="https://x.example">link</a> <img src="https://x.example/p.jpg" alt="pic">',
            },
          ]}
          mentionHighlight
        />
      );
      // nh3-allowed marks survive.
      expect(container.querySelector('strong')?.textContent).toBe('bold');
      expect(container.querySelector('a')?.getAttribute('href')).toBe('https://x.example');
      // Headings and inline images are dropped to match the server allowlist;
      // the heading's text is kept (unwrapped), the image has none.
      expect(container.querySelector('h1')).toBeNull();
      expect(container.querySelector('img')).toBeNull();
      expect(container.textContent).toContain('Big');
    });

    it('leaves blog paragraphs on the broad STREAMFIELD allowlist (img preserved)', () => {
      const { container } = render(
        <StreamFieldRenderer
          blocks={[
            {
              type: 'paragraph',
              value: '<p>x</p><img src="https://x.example/p.jpg" alt="pic">',
            },
          ]}
        />
      );
      // No mentionHighlight → blog path → the inline image survives, proving the
      // tightening is forum-scoped and did not regress blog rendering.
      expect(container.querySelector('img')?.getAttribute('src')).toBe('https://x.example/p.jpg');
    });
  });

  describe('Performance', () => {
    it('renders many blocks efficiently', () => {
      const blocks: StreamFieldBlock[] = Array.from({ length: 50 }, (_, i) => ({
        id: `${i}`,
        type: 'heading' as const,
        value: `Heading ${i}`,
      }));

      const { container } = render(<StreamFieldRenderer blocks={blocks} />);

      const headings = container.querySelectorAll('h2');
      expect(headings).toHaveLength(50);
    });
  });

  describe('Forum quote blocks (todo 276 / audit M1)', () => {
    // The composer now emits `quote` (forumBody.ts lifts a top-level blockquote
    // into its own block), so this value is no longer direct-POST-only. The
    // server still leaves it unsanitized ("text by contract", api/sanitize.py),
    // so the FORUM path must escape it rather than run it through the broad blog
    // STREAMFIELD DOMPurify preset.
    it('renders a forum quote as escaped text, never as markup', () => {
      const blocks: StreamFieldBlock[] = [
        { id: 'q1', type: 'quote', value: '<script>alert(1)</script><b>bold</b>' },
      ];

      const { container } = render(<StreamFieldRenderer blocks={blocks} mentionHighlight />);

      // Visible as literal characters...
      expect(screen.getByText('<script>alert(1)</script><b>bold</b>')).toBeInTheDocument();
      // ...having produced no live nodes.
      expect(container.querySelector('script')).toBeNull();
      expect(container.querySelector('b')).toBeNull();
    });

    it('preserves the paragraph joins forumBody.ts writes into a quote value', () => {
      const blocks: StreamFieldBlock[] = [{ id: 'q2', type: 'quote', value: 'one\n\ntwo' }];

      const { container } = render(<StreamFieldRenderer blocks={blocks} mentionHighlight />);

      // whitespace-pre-line is what renders the "\n\n" join as two lines rather
      // than collapsing it to "one two".
      const quote = container.querySelector('blockquote div');
      expect(quote?.className).toContain('whitespace-pre-line');
      expect(quote?.textContent).toBe('one\n\ntwo');
    });

    it('leaves the BLOG quote path on rich text (trusted Wagtail editors)', () => {
      // No mentionHighlight -> blog content keeps the sanitized-HTML path, so
      // the forum fix must not regress blog rendering.
      const blocks: StreamFieldBlock[] = [{ id: 'q3', type: 'quote', value: '<em>styled</em>' }];

      const { container } = render(<StreamFieldRenderer blocks={blocks} />);

      expect(container.querySelector('em')).not.toBeNull();
    });
  });

  describe('post_quote blocks (todo 342)', () => {
    const ada = { username: 'ada', display_name: 'Ada', avatar: null, trust_level: 1 };
    const available: PostQuoteBlockValue = {
      text: 'water less',
      post_id: 5,
      available: true,
      topic_id: 12,
      author: ada,
      is_blocked: false,
      is_muted: false,
    };
    // The attribution links need a Router; the other block tests render bare.
    const renderQuote = (value: PostQuoteBlockValue, currentTopicId?: number) =>
      render(
        <MemoryRouter>
          <StreamFieldRenderer
            blocks={[{ id: 'pq', type: 'post_quote', value }]}
            mentionHighlight
            currentTopicId={currentTopicId}
          />
        </MemoryRouter>
      );

    it('renders an available quote with its author and a link to the quoted post in this topic', () => {
      const { container } = renderQuote(available, 12);

      expect(screen.getByText('water less')).toBeInTheDocument();
      expect(screen.getByRole('link', { name: '@Ada' })).toHaveAttribute(
        'href',
        '/forum/users/ada'
      );
      expect(screen.getByRole('link', { name: 'this topic' }).getAttribute('href')).toMatch(
        /#post-5$/
      );
      expect(container.textContent).not.toContain('no longer available');
    });

    it('opens a body link in a new tab but keeps the quote and mention links in this tab (todo 448 item 13)', () => {
      render(
        <MemoryRouter>
          <StreamFieldRenderer
            blocks={[
              { id: 'pq', type: 'post_quote', value: available },
              {
                id: 'p',
                type: 'paragraph',
                // As the server stores it: nh3 sets target on every body <a>.
                value:
                  '<p><a href="https://x.example/" target="_blank" rel="noopener noreferrer nofollow">out</a></p>',
              },
            ]}
            mentionHighlight
            currentTopicId={12}
          />
        </MemoryRouter>
      );

      const out = screen.getByRole('link', { name: 'out' });
      expect(out).toHaveAttribute('target', '_blank');
      expect(out).toHaveAttribute('rel', 'noopener noreferrer nofollow');
      expect(screen.getByRole('link', { name: 'this topic' })).not.toHaveAttribute('target');
      expect(screen.getByRole('link', { name: '@Ada' })).not.toHaveAttribute('target');
    });

    it('does not link a quote of a post in another topic (the envelope carries no board)', () => {
      const { container } = renderQuote({ ...available, topic_id: 99 }, 12);

      expect(screen.getByRole('link', { name: '@Ada' })).toBeInTheDocument();
      expect(screen.queryByRole('link', { name: 'this topic' })).not.toBeInTheDocument();
      expect(container.querySelector('footer')).toHaveTextContent('@Ada in another topic');
    });

    it('renders the text with a muted note when the quoted post is no longer available', () => {
      renderQuote({ ...available, available: false, topic_id: null, author: null }, 12);

      expect(screen.getByText('water less')).toBeInTheDocument();
      expect(screen.getByText('Quoted post is no longer available')).toBeInTheDocument();
      expect(screen.queryByRole('link')).not.toBeInTheDocument();
    });

    it('renders the quoted text as inert escaped text, never as HTML', () => {
      // Plain text by contract, unsanitized server-side: a direct API POST can
      // put markup in it, and it must come out as characters.
      const payload = '<script>alert(1)</script><img src=x onerror=alert(2)>quoted';
      const { container } = renderQuote({ ...available, text: payload }, 12);

      expect(container.querySelector('script')).toBeNull();
      expect(container.querySelector('img')).toBeNull();
      expect(container.querySelector('[onerror]')).toBeNull();
      expect(container.textContent).toContain(payload);
    });

    it('does not link a [deleted] quoted author', () => {
      renderQuote(
        {
          ...available,
          author: {
            username: '[deleted]',
            display_name: '[deleted]',
            avatar: null,
            trust_level: null,
          },
        },
        12
      );

      expect(screen.queryByRole('link', { name: '@[deleted]' })).not.toBeInTheDocument();
      expect(screen.getByText('@[deleted]')).toBeInTheDocument();
    });

    it('collapses a quote from an author the viewer has blocked, with a local "Show anyway" reveal', async () => {
      const { container } = renderQuote({ ...available, is_blocked: true }, 12);

      expect(screen.getByText('Quote from a member you blocked.')).toBeInTheDocument();
      // COLLAPSE, not hide: the block stays in the flow, but neither the
      // excerpt nor the author reach the DOM until the viewer asks.
      expect(screen.queryByText('water less')).not.toBeInTheDocument();
      expect(container.textContent).not.toContain('Ada');
      expect(screen.queryByRole('link')).not.toBeInTheDocument();

      await userEvent.click(screen.getByRole('button', { name: 'Show anyway' }));

      expect(screen.getByText('water less')).toBeInTheDocument();
      expect(screen.getByRole('link', { name: '@Ada' })).toBeInTheDocument();
      expect(screen.queryByText('Quote from a member you blocked.')).not.toBeInTheDocument();
    });

    it('collapses a muted author with its own wording, and a block outranks a mute', () => {
      const { unmount } = renderQuote({ ...available, is_muted: true }, 12);

      expect(screen.getByText('Quote from a member you muted.')).toBeInTheDocument();
      expect(screen.queryByText('water less')).not.toBeInTheDocument();
      expect(screen.getByRole('button', { name: 'Show anyway' })).toBeInTheDocument();
      unmount();

      renderQuote({ ...available, is_blocked: true, is_muted: true }, 12);

      expect(screen.getByText('Quote from a member you blocked.')).toBeInTheDocument();
      expect(screen.queryByText('Quote from a member you muted.')).not.toBeInTheDocument();
    });

    it('renders the normal card when neither signal is set, or when an older payload omits them', () => {
      const { unmount } = renderQuote(available, 12);

      expect(screen.getByText('water less')).toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Show anyway' })).not.toBeInTheDocument();
      unmount();

      // Fixtures and payloads from before the collapse signals: absence is
      // "not collapsed", never a crash.
      const { is_blocked: _b, is_muted: _m, ...legacy } = available;
      renderQuote(legacy as PostQuoteBlockValue, 12);

      expect(screen.getByText('water less')).toBeInTheDocument();
      expect(screen.getByRole('link', { name: '@Ada' })).toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Show anyway' })).not.toBeInTheDocument();
    });
  });

  describe('an image deleted after posting (todo 374)', () => {
    // serialize_forum_body: "A referenced image missing from the map (e.g.
    // deleted after posting) serializes as None". Destructuring that null took
    // the whole post render down. Latent until todo 374 gave members a delete
    // button; reachable by anyone tidying their own photos afterwards.
    const deleted: StreamFieldBlock[] = [{ type: 'image', value: null, id: 'b1' }];
    const present: StreamFieldBlock[] = [
      {
        type: 'image',
        value: { id: 9, url: '/media/x.jpg', alt: 'a fern', decorative: false },
        id: 'b2',
      },
    ];

    it('positive control: a live image still renders an <img>', () => {
      const { container } = render(<StreamFieldRenderer blocks={present} />);
      expect(container.querySelector('img')).not.toBeNull();
    });

    it('renders a placeholder instead of crashing the post', () => {
      const { container } = render(<StreamFieldRenderer blocks={deleted} />);
      expect(screen.getByTestId('image-unavailable')).toBeInTheDocument();
      expect(container.querySelector('img')).toBeNull();
    });

    it('the rest of the post still renders around it', () => {
      const mixed: StreamFieldBlock[] = [
        { type: 'paragraph', value: '<p>before</p>', id: 'a' },
        { type: 'image', value: null, id: 'b' },
        { type: 'paragraph', value: '<p>after</p>', id: 'c' },
      ];
      render(<StreamFieldRenderer blocks={mixed} />);
      expect(screen.getByText('before')).toBeInTheDocument();
      expect(screen.getByText('after')).toBeInTheDocument();
    });
  });
});

describe('StreamFieldRenderer link_preview blocks (todo 428)', () => {
  const url = 'https://example.com/articles/growing-basil?utm=x';

  it('renders a stored link card with the short address, not the URL', () => {
    const { container } = render(
      <StreamFieldRenderer
        mentionHighlight
        blocks={[
          {
            id: 'lp',
            type: 'link_preview',
            value: {
              url,
              title: 'Growing basil',
              description: 'Sun and water.',
              site_name: 'Example',
              domain: 'example.com',
              image_url: null,
            },
          },
        ]}
      />
    );

    const link = screen.getByRole('link', { name: 'Growing basil, https://example.com/…' });
    expect(link).toHaveAttribute('href', url);
    expect(container.textContent).not.toContain(url);
    expect(screen.queryByText('Unsupported block type')).toBeNull();
  });

  it('renders nothing for a card the server served as null', () => {
    const { container } = render(
      <StreamFieldRenderer blocks={[{ id: 'lp', type: 'link_preview', value: null }]} />
    );

    expect(screen.queryByText('Unsupported block type')).toBeNull();
    expect(container.querySelector('a')).toBeNull();
  });
});
