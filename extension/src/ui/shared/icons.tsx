/** Lifeboat's own line icons: 16 by 16, drawn with strokes so they take the text colour. */
import type { JSX } from 'preact';

type IconProps = { class?: string };

function icon(path: JSX.Element, filled = false) {
  return function Icon({ class: className }: IconProps) {
    return (
      <svg class={className} viewBox="0 0 16 16" width="16" height="16" fill={filled ? 'currentColor' : 'none'} stroke={filled ? 'none' : 'currentColor'} stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false">
        {path}
      </svg>
    );
  };
}

export const PlusIcon = icon(<path d="M8 3.5v9M3.5 8h9" />);
export const CloseIcon = icon(<path d="M4.5 4.5l7 7M11.5 4.5l-7 7" />);
export const SearchIcon = icon(
  <>
    <circle cx="7" cy="7" r="4.25" />
    <path d="M10.2 10.2L13.5 13.5" />
  </>,
);
export const MoreIcon = icon(
  <>
    <circle cx="3.5" cy="8" r="1.1" />
    <circle cx="8" cy="8" r="1.1" />
    <circle cx="12.5" cy="8" r="1.1" />
  </>,
  true,
);
export const ChevronIcon = icon(<path d="M6 4l4 4-4 4" />);
export const BackIcon = icon(<path d="M9.5 3.5L5 8l4.5 4.5" />);
export const FolderIcon = icon(<path d="M2 5.2c0-.9.7-1.7 1.6-1.7h2.6l1.4 1.6h4.8c.9 0 1.6.7 1.6 1.6v4.6c0 .9-.7 1.7-1.6 1.7H3.6c-.9 0-1.6-.8-1.6-1.700z" />);
export const FolderOpenIcon = icon(
  <>
    <path d="M2 11.6V5.2c0-.9.7-1.700 1.600-1.700h2.600l1.400 1.600h4.300c.9 0 1.600.7 1.600 1.600v.5" />
    <path d="M2.200 12.300l1.500-4.200c.2-.6.700-.9 1.300-.9h8.300c.7 0 1.200.7.900 1.400l-1.300 3.500c-.2.500-.700.900-1.300.900H3.100c-.600 0-1.100-.400-.900-.700z" />
  </>,
);
export const ArchiveIcon = icon(
  <>
    <rect x="2" y="3" width="12" height="3.2" rx="1" />
    <path d="M3.200 6.200v5.300c0 .8.700 1.500 1.500 1.500h6.600c.8 0 1.500-.7 1.500-1.500V6.200M6.500 9h3" />
  </>,
);
export const SettingsIcon = icon(
  <>
    <path d="M2.500 4.500h6M11.500 4.500h2M2.500 11.500h2M7.500 11.500h6" />
    <circle cx="10" cy="4.500" r="1.500" />
    <circle cx="6" cy="11.500" r="1.500" />
  </>,
);
export const ReturnIcon = icon(<path d="M6.500 4L3 7.500 6.500 11M3.500 7.500h6.300a3 3 0 010 6H8.500" />);
export const PinIcon = icon(<path d="M9.800 2.300l3.900 3.900-1.700.5-2.300 2.300.3 3-1.200 1.200-2.700-2.700-3.400 3.400M6.100 10.500L3.400 7.800l1.200-1.200 3 .3 2.300-2.300z" />);
export const SparkIcon = icon(<path d="M8 2l1.500 4.500L14 8l-4.500 1.500L8 14l-1.500-4.500L2 8l4.500-1.500z" />);
export const CheckIcon = icon(<path d="M3.500 8.500l3 3 6-7" />);
export const DownloadIcon = icon(<path d="M8 2.500v7.500M4.800 7.200L8 10.400l3.200-3.200M3 13h10" />);
export const UploadIcon = icon(<path d="M8 10.500V3M4.800 6.200L8 3l3.200 3.200M3 13h10" />);
export const WindowIcon = icon(
  <>
    <rect x="2" y="3" width="12" height="10" rx="1.800" />
    <path d="M2 6h12" />
  </>,
);
export const GlobeIcon = icon(
  <>
    <circle cx="8" cy="8" r="5.750" />
    <path d="M2.300 8h11.400M8 2.300c1.800 1.600 2.700 3.500 2.700 5.700S9.800 12.100 8 13.700M8 2.300C6.200 3.900 5.300 5.800 5.300 8s.9 4.100 2.700 5.700" />
  </>,
);
export const ClockIcon = icon(
  <>
    <circle cx="8" cy="8" r="5.750" />
    <path d="M8 4.800V8l2.200 1.500" />
  </>,
);
export const BoltIcon = icon(<path d="M8.800 2L3.500 9h4l-.8 5 5.300-7h-4z" />);
export const StarIcon = icon(<path d="M8 2.300l1.700 3.600 3.900.5-2.900 2.700.8 3.900L8 11.100 4.500 13l.8-3.900-2.900-2.700 3.900-.5z" />);
export const TrashIcon = icon(<path d="M3 4.500h10M6.500 4.500V3h3v1.500M4.500 4.500l.5 8c0 .6.500 1 1 1h4c.5 0 1-.4 1-1l.5-8M6.800 7v4M9.200 7v4" />);
