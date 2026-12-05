/**
 * The command ids are a contract between the three Lifeboat products
 * (shared/schema/commands.json): they are the keys of `settings.shortcuts` in
 * the shared backup file. The extension must use exactly those ids for the
 * commands it has.
 */
import { describe, expect, it } from 'vitest';
import contract from '@shared/schema/commands.json';
import { COMMANDS, manifestCommands } from '../../src/core/commands';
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

describe('the canonical command ids', () => {
  it('every command of the extension has a canonical id, and one the contract gives to the extension', () => {
    for (const command of COMMANDS) {
      if (COMMAND_BAR_ONLY.has(command.id)) continue;
      expect(canonical.has(command.id), `${command.id} is not in shared/schema/commands.json`).toBe(true);
      expect(forExtension.has(command.id), `${command.id} is not listed for the extension`).toBe(true);
    }
  });

  it('every command the contract gives to the extension exists in the extension', () => {
    const mine = new Set(COMMANDS.map((command) => command.id));
    expect([...forExtension].filter((id) => !mine.has(id))).toEqual([]);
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
