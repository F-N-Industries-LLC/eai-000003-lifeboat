/** Boosts as data (E4): compiling one to CSS, the document operations, and the single-Boost file. */
import { describe, expect, it } from 'vitest';
import { clampTextSize, compileBoost, fontStack, INVERT_CLASS, isSafeSelector, luminanceOf, needsInvert } from '../../src/core/boost-css';
import { BOOST_FILE_FORMAT, boostFileName, boostHasEffect, boostSite, deleteBoost, exportBoostFile, findBoost, hideElement, importBoost, readBoostFile, saveBoost, showElement } from '../../src/core/boosts';
import { ensureSpace, exportBackup, readBackup } from '../../src/core/backup';
import type { Boost } from '../../src/core/model';
import { emptyDocument } from '../../src/core/model';
import { toTime } from '../../src/core/util';

const NOW = Date.UTC(2026, 11, 4, 9, 0, 0);
const boost = (fields: Partial<Boost> = {}): Boost => ({ id: 'b1', site: 'example.com', enabled: true, ...fields });

describe('compiling a Boost to CSS', () => {
  it('an empty Boost compiles to nothing, and is not marked as changing the page', () => {
    expect(compileBoost(boost())).toBe('');
    expect(boostHasEffect(boost())).toBe(false);
    expect(boostHasEffect(boost({ textSize: 100 }))).toBe(false);
    expect(boostHasEffect(boost({ tint: '#FF0000' }))).toBe(true);
    expect(boostHasEffect(boost({ javascript: 'alert(1)', javascriptEnabled: false }))).toBe(false);
  });

  it('puts the controls first and the user’s own CSS last, so it can override them', () => {
    const css = compileBoost(boost({ tint: '#3B82F6', colorScheme: 'dark', font: 'serif', textSize: 120, hiddenElements: ['#ad', '.cookie-banner'], css: 'body { margin: 0 }' }));
    const order = ['color-scheme: dark', 'background: #3B82F6', 'font-family: Georgia', 'zoom: 1.2', '#ad { display: none !important; }', '.cookie-banner { display: none !important; }', 'body { margin: 0 }'].map((part) => css.indexOf(part));
    expect(order.every((at) => at >= 0)).toBe(true);
    expect([...order].sort((a, b) => a - b)).toEqual(order);
    // The tint lets every click through.
    expect(css).toContain('pointer-events: none');
  });

  it('inverts only when the page was measured and does not follow the wanted scheme', () => {
    expect(compileBoost(boost({ colorScheme: 'dark' }))).not.toContain('invert(1)');
    const inverted = compileBoost(boost({ colorScheme: 'dark' }), { invert: true });
    expect(inverted).toContain(`:root.${INVERT_CLASS}`);
    expect(inverted).toContain('invert(1) hue-rotate(180deg)');
    // Pictures are flipped back.
    expect(inverted).toMatch(/:is\(img, picture, video/);
  });

  it('decides about inverting from what the page looks like', () => {
    expect(luminanceOf('rgb(255, 255, 255)')).toBeCloseTo(1);
    expect(luminanceOf('rgb(0, 0, 0)')).toBe(0);
    expect(luminanceOf('rgba(0, 0, 0, 0)')).toBeNull();
    // A white page asked to be dark needs inverting; one that already went dark does not.
    expect(needsInvert('dark', { background: 1, text: 0 })).toBe(true);
    expect(needsInvert('dark', { background: 0.02, text: 0.9 })).toBe(false);
    // No background of its own: the page followed `color-scheme` if its text went light.
    expect(needsInvert('dark', { background: null, text: 0.9 })).toBe(false);
    expect(needsInvert('dark', { background: null, text: 0.01 })).toBe(true);
    expect(needsInvert('light', { background: 0.03, text: 0.9 })).toBe(true);
  });

  it('never lets a font name, a size or a selector break out of its rule', () => {
    expect(fontStack('mono')).toContain('ui-monospace');
    expect(fontStack('Comic Sans MS')).toBe('"Comic Sans MS", system-ui, sans-serif');
    expect(fontStack('x"; } body { display:none')).toBe('"x  body  displaynone", system-ui, sans-serif');
    expect(fontStack('')).toBeNull();
    expect(clampTextSize(100)).toBeNull();
    expect(clampTextSize(1000)).toBe(300);
    expect(clampTextSize(10)).toBe(50);
    expect(clampTextSize(Number.NaN)).toBeNull();
    expect(isSafeSelector('#main > .ad[data-slot="top{1}"]')).toBe(true);
    expect(isSafeSelector('div } body { display: none')).toBe(false);
    expect(isSafeSelector('a, b; c')).toBe(false);
    expect(isSafeSelector('@import url(x)')).toBe(false);
    expect(isSafeSelector('')).toBe(false);
    const css = compileBoost(boost({ hiddenElements: ['.ok', 'x } html { display:none'] }));
    expect(css).toBe('.ok { display: none !important; }');
  });
});

describe('Boosts in the document', () => {
  it('names the site without www and refuses what is not a site', () => {
    expect(boostSite('https://www.Example.com/a?b')).toBe('example.com');
    expect(boostSite('WWW.example.com')).toBe('example.com');
    expect(boostSite('localhost:8080')).toBe('localhost');
    expect(boostSite('chrome://extensions')).toBeNull();
    expect(boostSite('')).toBeNull();
  });

  it('creates one Boost per site, stamps every change, and leaves a tombstone when deleted', () => {
    const doc = emptyDocument();
    const made = saveBoost(doc, 'example.com', { tint: '#ff0000' }, NOW);
    expect(made).toMatchObject({ site: 'example.com', enabled: true, tint: '#FF0000', javascriptEnabled: false, updatedAt: toTime(NOW) });
    saveBoost(doc, 'example.com', { textSize: 130, tint: 'red' as never }, NOW + 1000);
    expect(doc.boosts).toHaveLength(1);
    expect(findBoost(doc, 'example.com')).toMatchObject({ textSize: 130, tint: null, updatedAt: toTime(NOW + 1000) });
    deleteBoost(doc, made.id, NOW + 2000);
    expect(doc.boosts).toEqual([]);
    expect(doc.tombstones).toEqual([{ id: made.id, deletedAt: toTime(NOW + 2000) }]);
  });

  it('Zap adds a selector once, creates the Boost if the site has none, and can be undone', () => {
    const doc = emptyDocument();
    hideElement(doc, 'news.example.com', '.cookie-banner', NOW);
    hideElement(doc, 'news.example.com', '.cookie-banner', NOW);
    hideElement(doc, 'news.example.com', '#newsletter', NOW);
    expect(findBoost(doc, 'news.example.com')?.hiddenElements).toEqual(['.cookie-banner', '#newsletter']);
    expect(hideElement(doc, 'news.example.com', 'a } b {', NOW)).toBeUndefined();
    showElement(doc, 'news.example.com', '.cookie-banner', NOW);
    expect(findBoost(doc, 'news.example.com')?.hiddenElements).toEqual(['#newsletter']);
  });
});

describe('the Boost file', () => {
  it('exports one Boost and reads it back', () => {
    const doc = emptyDocument();
    const made = saveBoost(doc, 'example.com', { tint: '#00AA88', css: 'h1 { color: teal }', hiddenElements: ['#ad'] }, NOW);
    expect(boostFileName(made)).toBe('example.com.lifeboat-boost.json');
    const text = exportBoostFile(made, NOW);
    expect(JSON.parse(text)).toMatchObject({ format: BOOST_FILE_FORMAT, version: 1, exportedAt: toTime(NOW), boost: { site: 'example.com', css: 'h1 { color: teal }' } });
    const read = readBoostFile(text);
    expect(read.ok && read.boost).toMatchObject({ site: 'example.com', tint: '#00AA88', css: 'h1 { color: teal }', hiddenElements: ['#ad'], javascriptEnabled: false });
  });

  it('imported JavaScript always arrives switched off, with a notice to give (E4 requirement 6)', () => {
    const source = emptyDocument();
    const armed = saveBoost(source, 'example.com', { javascript: 'document.title = "x"', javascriptEnabled: true }, NOW);
    const read = readBoostFile(exportBoostFile(armed, NOW));
    if (!read.ok) throw new Error(read.message);
    expect(read.boost.javascriptEnabled).toBe(false);

    const target = emptyDocument();
    const fresh = importBoost(target, read.boost, NOW);
    expect(fresh).toMatchObject({ replaced: false, javascriptOff: true });
    expect(fresh.boost).toMatchObject({ javascript: 'document.title = "x"', javascriptEnabled: false });

    // Importing over a Boost whose JavaScript is running turns it off too: the code is no longer the code that was read.
    saveBoost(target, 'example.com', { javascriptEnabled: true }, NOW);
    const again = importBoost(target, read.boost, NOW + 1);
    expect(again.replaced).toBe(true);
    expect(target.boosts).toHaveLength(1);
    expect(target.boosts[0]?.javascriptEnabled).toBe(false);
  });

  it('refuses what is not a Boost file, whole, in plain words', () => {
    expect(readBoostFile('not json')).toEqual({ ok: false, message: 'This file is not a Lifeboat Boost: it is not valid JSON.' });
    expect(readBoostFile('{"format":"lifeboat-backup"}')).toMatchObject({ ok: false });
    expect(readBoostFile(JSON.stringify({ format: BOOST_FILE_FORMAT, version: 99, boost: {} }))).toMatchObject({ ok: false, message: expect.stringContaining('newer Lifeboat') });
    expect(readBoostFile(JSON.stringify({ format: BOOST_FILE_FORMAT, version: 1, boost: { site: 'chrome://settings' } }))).toMatchObject({ ok: false });
  });

  it('Boosts travel in the backup file (E4 requirement 8)', () => {
    const doc = emptyDocument();
    ensureSpace(doc, 'chrome', NOW);
    saveBoost(doc, 'example.com', { tint: '#112233', css: 'p { line-height: 2 }', hiddenElements: ['#ad'] }, NOW);
    const file = exportBackup(doc, { now: NOW, appVersion: '1.0.0' });
    expect(file.boosts).toHaveLength(1);
    const read = readBackup(JSON.stringify(file));
    if (!read.ok) throw new Error(read.message);
    expect(read.file.boosts?.[0]).toMatchObject({ site: 'example.com', tint: '#112233', css: 'p { line-height: 2 }', hiddenElements: ['#ad'] });
  });
});
