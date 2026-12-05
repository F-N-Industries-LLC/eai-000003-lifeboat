/** Saving and reading files in an extension page, with no special permission. */

/** Saves text as a file through the browser's ordinary download path. */
export function saveTextFile(fileName: string, text: string, type = 'application/json'): void {
  const url = URL.createObjectURL(new Blob([text], { type }));
  const link = document.createElement('a');
  link.href = url;
  link.download = fileName;
  link.rel = 'noopener';
  document.body.append(link);
  link.click();
  link.remove();
  setTimeout(() => URL.revokeObjectURL(url), 30_000);
}

export function readFileBytes(file: Blob): Promise<Uint8Array> {
  return file.arrayBuffer().then((buffer) => new Uint8Array(buffer));
}

/**
 * Counts Arc Boosts in a folder the user picked: each folder directly inside
 * it that holds a `boost.config.json` or a `manifest.json` (shared/fixtures/arc/FORMAT.md).
 * `paths` are the picked files' paths relative to the parent of the picked folder.
 */
export function countBoostFolders(paths: readonly string[]): number {
  const boosts = new Set<string>();
  for (const path of paths) {
    const parts = path.split('/').filter(Boolean);
    // <picked folder>/<boost>/<file>
    if (parts.length === 3 && (parts[2] === 'boost.config.json' || parts[2] === 'manifest.json')) boosts.add(parts[1] as string);
  }
  return boosts.size;
}

export function plural(count: number, one: string, many = `${one}s`): string {
  return `${count} ${count === 1 ? one : many}`;
}

/** "3 minutes ago", "yesterday", "12 Nov": short and plain. */
export function timeAgo(then: number, now: number): string {
  const seconds = Math.max(0, Math.round((now - then) / 1000));
  if (seconds < 60) return 'just now';
  const minutes = Math.round(seconds / 60);
  if (minutes < 60) return `${minutes} min ago`;
  const hours = Math.round(minutes / 60);
  if (hours < 24) return `${hours} ${hours === 1 ? 'hour' : 'hours'} ago`;
  const days = Math.round(hours / 24);
  if (days === 1) return 'yesterday';
  if (days < 7) return `${days} days ago`;
  return new Date(then).toLocaleDateString(undefined, { day: 'numeric', month: 'short', ...(days > 300 ? { year: 'numeric' } : {}) });
}
