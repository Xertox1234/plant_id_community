import { describe, expect, it } from 'vitest';
import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { useRef, type ReactNode } from 'react';
import { useModalFocus } from './useModalFocus';

function Dialog({ children }: { children: ReactNode }) {
  const ref = useRef<HTMLDivElement>(null);
  useModalFocus(true, ref, () => {});
  return (
    <>
      <button>Before</button>
      <div ref={ref} role="dialog" tabIndex={-1}>
        {children}
      </div>
      <button>After</button>
    </>
  );
}

const heading = (
  <h2 tabIndex={-1} data-autofocus>
    Title
  </h2>
);
const radios = (checked: string | null) =>
  ['a', 'b', 'c'].map((value) => (
    <input
      key={value}
      type="radio"
      name="reason"
      aria-label={value}
      defaultChecked={value === checked}
    />
  ));
const radio = (name: string) => screen.getByRole('radio', { name });
const button = (name: string) => screen.getByRole('button', { name });
const tab = () => userEvent.tab();
const back = () => userEvent.tab({ shift: true });

describe('useModalFocus: Tab stays in the dialog', () => {
  it('wraps between the first and last controls', async () => {
    render(
      <Dialog>
        <button data-autofocus>One</button>
        <button>Two</button>
        <button disabled>Off</button>
      </Dialog>
    );
    expect(button('One')).toHaveFocus();
    await back();
    expect(button('Two')).toHaveFocus();
    await tab();
    expect(button('One')).toHaveFocus();
    await tab();
    expect(button('Two')).toHaveFocus();
  });

  it('goes back from a focused heading, or the dialog itself, to the last control', async () => {
    render(
      <Dialog>
        {heading}
        <button>One</button>
        <button>Two</button>
      </Dialog>
    );
    expect(screen.getByRole('heading')).toHaveFocus();
    await back();
    expect(button('Two')).toHaveFocus();
    screen.getByRole('dialog').focus();
    await back();
    expect(button('Two')).toHaveFocus();
  });

  it('goes on from a focused note after the last control to the first', async () => {
    render(
      <Dialog>
        <button>One</button>
        <button>Two</button>
        <p tabIndex={-1}>Note</p>
      </Dialog>
    );
    screen.getByText('Note').focus();
    await tab();
    expect(button('One')).toHaveFocus();
  });

  it('pulls focus back in from outside', async () => {
    render(
      <Dialog>
        <button>One</button>
        <button>Two</button>
      </Dialog>
    );
    button('After').focus();
    await tab();
    expect(button('One')).toHaveFocus();
    button('Before').focus();
    await back();
    expect(button('Two')).toHaveFocus();
  });

  it('counts a checked radio group at the start as one stop', async () => {
    render(
      <Dialog>
        {heading}
        {radios('b')}
        <button>Send</button>
      </Dialog>
    );
    radio('b').focus();
    await back();
    expect(button('Send')).toHaveFocus();
    await tab();
    expect(radio('b')).toHaveFocus();
  });

  it('enters an unchecked group at its near end', async () => {
    render(
      <Dialog>
        {radios(null)}
        <button>Send</button>
      </Dialog>
    );
    button('Send').focus();
    await tab();
    expect(radio('a')).toHaveFocus();
    await back();
    expect(button('Send')).toHaveFocus();
  });

  it('counts a group at the end as one stop too', async () => {
    const { rerender } = render(
      <Dialog>
        <button>One</button>
        {radios(null)}
      </Dialog>
    );
    button('One').focus();
    await back();
    expect(radio('c')).toHaveFocus();
    radio('a').focus();
    await tab();
    expect(button('One')).toHaveFocus();
    rerender(
      <Dialog>
        <button>One</button>
        <div key="new">{radios('a')}</div>
      </Dialog>
    );
    await back();
    expect(radio('a')).toHaveFocus();
    await tab();
    expect(button('One')).toHaveFocus();
  });
});
