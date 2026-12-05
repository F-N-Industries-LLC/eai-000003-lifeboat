/**
 * The command ids are a contract between the three Lifeboat products
 * (shared/schema/commands.json): they are the keys of `settings.shortcuts` in
 * the shared backup file. The extension must use exactly those ids for the
 * commands it has.
 */
import { describe, expect, it } from 'vitest';
import contract from '@shared/schema/commands.json';
import { applyMerge, applyReplace, exportBackup, serializeBackup, validateBackup } from '../../src/core/backup';
import { commandPhrases, COMMANDS, manifestCommands } from '../../src/core/commands';
import { emptyDocument } from '../../src/core/model';
import { buildManifest } from '../../src/manifest';

interface ContractCommand {
  id: string;
  title: string;
  products: string[];
}

/** `space.switch1` in the contract stands for `space.switch1` to `space.switch9`. */
function expand(command: ContractCommand): string[] {
  return command.id === 'space.switch1' ? [1, 2, 3, 4, 5, 6, 7, 8, 9].map((n) => `space.switch${n}`) : [command.id];
}

const all = (contract as { commands: ContractCommand[] }).commands;
const canonical = new Set(all.flatMap(expand));
const forExtension = new Set(all.filter((command) => command.products.includes('extension')).flatMap(expand));
/** Rows the command bar lists once per Space; never a shortcut, so never a key of `settings.shortcuts`. */
const COMMAND_BAR_ONLY = new Set(['space.switch']);
/**
 * Commands the contract lists for the extension that the extension does not have. Empty: every
 * one is built. The test below fails when the contract grows without the extension following.
 */
const NOT_BUILT_YET: string[] = ['import.bookmarks'];

describe('the canonical command ids', () => {
  it('every command of the extension has a canonical id, and one the contract gives to the extension', () => {
    for (const command of COMMANDS) {
      if (COMMAND_BAR_ONLY.has(command.id)) continue;
      expect(canonical.has(command.id), `${command.id} is not in shared/schema/commands.json`).toBe(true);
      expect(forExtension.has(command.id), `${command.id} is not listed for the extension`).toBe(true);
    }
  });

  it('every command the contract gives to the extension exists in the extension, but for the named ones whose features are not built', () => {
    const mine = new Set(COMMANDS.map((command) => command.id));
    expect([...forExtension].filter((id) => !mine.has(id)).sort()).toEqual(NOT_BUILT_YET);
  });

  it('the title each command has in the contract is one of the whole phrases that run it (X6)', () => {
    for (const entry of all.filter((command) => command.products.includes('extension') && !NOT_BUILT_YET.includes(command.id))) {
      for (const id of expand(entry)) {
        const command = COMMANDS.find((mine) => mine.id === id);
        const title = id === entry.id ? entry.title.replace(' (and space.switch2 to space.switch9)', '') : entry.title.replace(/Space 1 .*$/, `Space ${id.slice(-1)}`);
        expect(command && commandPhrases(command), id).toContain(title);
      }
    }
  });

  it('a shortcut stored for a command the extension does not have survives a backup round trip', () => {
    const stored = { 'help.revealLog': 'Alt+Shift+I', 'tab.openInBrowser': 'Alt+O' };
    const doc = emptyDocument();
    doc.settings.shortcuts = { ...doc.settings.shortcuts, ...stored };
    const now = Date.parse('2026-12-01T10:00:00Z');
    const file = exportBackup(doc, { now, appVersion: '1.0.0' });
    expect(validateBackup(JSON.parse(serializeBackup(file)))).toEqual([]);
    expect(file.settings.shortcuts).toMatchObject(stored);
    // Read back on a device with other shortcuts of its own, both ways of importing.
    expect(applyReplace(emptyDocument(), file, now).doc.settings.shortcuts).toMatchObject(stored);
    expect(applyMerge(emptyDocument(), file, now).doc.settings.shortcuts).toMatchObject(stored);
  });

  it('the command-bar-only rows are not shortcuts, so they never become keys of settings.shortcuts', () => {
    for (const id of COMMAND_BAR_ONLY) {
      const command = COMMANDS.find((entry) => entry.id === id);
      expect(command?.perSpace || command?.perTab).toBe(true);
      expect(manifestCommands()[id]).toBeUndefined();
    }
  });

  it('the names the browser binds shortcuts to are the canonical ids, in both builds', () => {
    for (const target of ['chrome', 'safari'] as const) {
      const names = Object.keys(buildManifest(target, { version: '1.0.0' }).commands as Record<string, unknown>);
      // The toolbar button's own shortcut is the browser's built-in name for "Show or hide the sidebar".
      for (const name of names.filter((entry) => entry !== '_execute_action')) expect(canonical.has(name), name).toBe(true);
      expect(names).toContain('_execute_action');
    }
  });

  it('no id is used twice', () => {
    const ids = COMMANDS.map((command) => command.id);
    expect(new Set(ids).size).toBe(ids.length);
  });
});
