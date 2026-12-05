// @vitest-environment happy-dom
/** Zap's selector (E4 requirement 3): unique now, and made of things that will still be there on the next visit. */
import { beforeEach, describe, expect, it } from 'vitest';
import { looksGenerated, selectorFor } from '../../src/core/selector';

const PAGE = `
  <header id="masthead"><nav class="nav is-open"><a href="/">Home</a><a href="/news">News</a></nav></header>
  <main>
    <div id="ember1234" class="css-1x2y3z4 promo">Subscribe!</div>
    <aside data-testid="cookie-banner" class="banner active">We use cookies</aside>
    <section class="stories">
      <article class="story"><h2>One</h2><p>First</p></article>
      <article class="story"><h2>Two</h2><p>Second</p></article>
      <article class="story featured"><h2>Three</h2><p>Third</p></article>
    </section>
    <div><div><span>deep</span></div><div><span>deeper</span></div></div>
  </main>
  <footer role="contentinfo">© Example</footer>`;

const one = (selector: string): Element => {
  const found = document.querySelectorAll(selector);
  expect(found, selector).toHaveLength(1);
  return found[0] as Element;
};

beforeEach(() => {
  document.body.innerHTML = PAGE;
});

describe('selectorFor', () => {
  it('uses a real id when the element has one', () => {
    expect(selectorFor(one('#masthead'))).toBe('#masthead');
  });

  it('skips ids and classes a framework generated, and prefers a test attribute or a named class', () => {
    expect(looksGenerated('ember1234')).toBe(true);
    expect(looksGenerated('css-1x2y3z4')).toBe(true);
    expect(looksGenerated('Card_title__x8Kq2')).toBe(true);
    expect(looksGenerated('cookie-banner')).toBe(false);
    expect(looksGenerated('story')).toBe(false);
    expect(selectorFor(one('.promo'))).toBe('div.promo');
    expect(selectorFor(one('[data-testid="cookie-banner"]'))).toBe('aside[data-testid="cookie-banner"]');
    expect(selectorFor(one('footer'))).toBe('footer[role="contentinfo"]');
  });

  it('leaves out classes that only say what state the element is in', () => {
    expect(selectorFor(one('nav'))).toBe('nav.nav');
  });

  it('uses position only when nothing else tells siblings apart, and as little of it as needed', () => {
    const second = document.querySelectorAll('article.story')[1] as Element;
    const selector = selectorFor(second) as string;
    expect(selector).toBe('article.story:nth-of-type(2)');
    expect(one(selector)).toBe(second);
    // The third has a class of its own: no position needed.
    expect(selectorFor(one('.featured'))).toBe('article.story.featured');
  });

  it('always returns a selector that matches exactly the element, even with nothing to go on', () => {
    for (const element of document.body.querySelectorAll('*')) {
      const selector = selectorFor(element);
      expect(selector, element.outerHTML.slice(0, 40)).not.toBeNull();
      expect(one(selector as string)).toBe(element);
    }
    const deeper = [...document.querySelectorAll('span')].find((span) => span.textContent === 'deeper') as Element;
    expect(selectorFor(deeper)).toMatch(/nth-of-type\(2\)/);
  });

  it('still finds the element after the page adds things around it', () => {
    const selector = selectorFor(one('[data-testid="cookie-banner"]')) as string;
    document.querySelector('main')?.insertAdjacentHTML('afterbegin', '<div class="new">New</div><aside class="banner">Another</aside>');
    expect(one(selector).textContent).toBe('We use cookies');
  });

  it('never offers to hide the whole page', () => {
    expect(selectorFor(document.body)).toBeNull();
    expect(selectorFor(document.documentElement)).toBeNull();
  });
});
