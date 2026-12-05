/** "Open in another browser" (X3): the lifeboat://open link and the choices offered. */
import { describe, expect, it } from 'vitest';
import { emptyDocument } from '../../src/core/model';
import type { LifeboatDocument, Rule, Space } from '../../src/core/model';
import { BROWSER_IDS, choiceLabel, elsewhereChoices, openElsewhereLink } from '../../src/core/open-elsewhere';
import { readJson } from '../helpers/fixtures';

const space = (fields: Partial<Space>): Space => ({ id: `aaaaaaaa-0000-4000-8000-00000000000${fields.order ?? 1}`, name: 'S', color: '#3B82F6', homeBrowser: 'chrome', archivePeriod: '12h', order: 1, ...fields });
const doc = (fields: Partial<LifeboatDocument> = {}, settings: LifeboatDocument['settings'] = {}): LifeboatDocument => ({ ...emptyDocument(), ...fields, settings });

describe('the lifeboat://open link', () => {
  it('percent-encodes the address so the apps read it back exactly, a space as %20 and never +', () => {
    const url = 'https://example.com/a b?q=1&x=a+b#top';
    const link = openElsewhereLink(url, { browser: 'brave', profile: null });
    expect(link).toBe('lifeboat://open?url=https%3A%2F%2Fexample.com%2Fa%20b%3Fq%3D1%26x%3Da%2Bb%23top&browser=brave');
    const parsed = new URL(link!.replace('lifeboat://open', 'https://x.invalid/open'));
    expect(parsed.searchParams.get('url')).toBe(url);
    expect(parsed.searchParams.get('browser')).toBe('brave');
    expect(parsed.searchParams.has('profile')).toBe(false);
  });

  it('names a Chromium profile by its directory', () => {
    expect(openElsewhereLink('https://example.org/', { browser: 'chrome', profile: 'Profile 2' })).toBe('lifeboat://open?url=https%3A%2F%2Fexample.org%2F&browser=chrome&profile=Profile%202');
  });

  it('never names a Safari profile, and refuses what the apps would refuse', () => {
    expect(openElsewhereLink('https://example.org/', { browser: 'safari', profile: 'Default' })).toBe('lifeboat://open?url=https%3A%2F%2Fexample.org%2F&browser=safari');
    expect(openElsewhereLink('chrome://settings/', { browser: 'brave', profile: null })).toBeNull();
    expect(openElsewhereLink('javascript:alert(1)', { browser: 'brave', profile: null })).toBeNull();
    expect(openElsewhereLink('https://example.org/', { browser: 'netscape', profile: null })).toBeNull();
  });

  it('knows exactly the browser ids of the shared schema', () => {
    const schema = readJson<{ $defs: { browserId: { description: string } } }>(`${__dirname}/../../../shared/schema/backup.schema.json`);
    const known = /Known values: ([^.]+)\./.exec(schema.$defs.browserId.description)?.[1]?.split(', ');
    expect([...BROWSER_IDS]).toEqual(known);
  });
});

describe('the choices offered', () => {
  it('lists the browsers the app has connected, leaving out this one, each followed by its known profiles', () => {
    const rules: Rule[] = [{ id: 'aaaaaaaa-0000-4000-8000-0000000000r1', matchType: 'hostIs', matchValue: 'example.com', sourceApp: null, destinationKind: 'profile', destinationValue: 'edge:Profile 1', enabled: true, order: 1 } as Rule];
    const spaces = [space({ order: 1, homeBrowser: 'brave', profile: 'Profile 2', profileName: 'Work' }), space({ order: 2, homeBrowser: 'chrome', profile: 'Default', profileName: 'Personal' }), space({ order: 3, homeBrowser: 'safari', profile: null })];
    const choices = elsewhereChoices(doc({ spaces, rules }, { connectedBrowsers: ['chrome', 'brave', 'safari'] }), 'chrome');
    expect(choices.map((choice) => choiceLabel(choice, (id) => id))).toEqual(['chrome, profile Personal', 'brave', 'brave, profile Work', 'safari', 'edge', 'edge, profile Profile 1']);
  });

  it('offers every browser of the schema when the app has not said which are connected', () => {
    const choices = elsewhereChoices(doc(), 'edge');
    expect(choices.map((choice) => choice.browser)).toEqual(BROWSER_IDS.filter((id) => id !== 'edge'));
    expect(choices.every((choice) => choice.profile === null)).toBe(true);
  });
});
