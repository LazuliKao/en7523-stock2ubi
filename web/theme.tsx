import type { TargetedKeyboardEvent } from 'preact';
import { useLayoutEffect, useRef, useState } from 'preact/hooks';
import { Icon } from './components';

const labels = { system: '跟随系统', light: '浅色', dark: '深色' };
type Theme = keyof typeof labels;
const themes = Object.keys(labels) as Theme[];
const storageKey = 'stock2ubi-theme';

function parseTheme(value: string | null): Theme {
  return value === 'light' || value === 'dark' ? value : 'system';
}

function savedTheme(): Theme {
  try { return parseTheme(localStorage.getItem(storageKey)); }
  catch { return 'system'; }
}

export function ThemePicker() {
  const [theme, setTheme] = useState(savedTheme);
  const [open, setOpen] = useState(false);
  const picker = useRef<HTMLDivElement>(null);
  const trigger = useRef<HTMLButtonElement>(null);
  const menu = useRef<HTMLDivElement>(null);
  const initialIndex = useRef(0);

  useLayoutEffect(() => {
    const system = matchMedia('(prefers-color-scheme: dark)');
    const apply = () => {
      document.documentElement.dataset.theme = theme === 'system' ? (system.matches ? 'dark' : 'light') : theme;
    };
    apply();
    if (theme === 'system') {
      system.addEventListener('change', apply);
      return () => system.removeEventListener('change', apply);
    }
  }, [theme]);

  useLayoutEffect(() => {
    if (!open) return;
    menu.current?.querySelectorAll('button')[initialIndex.current]?.focus();
    const outside = (event: PointerEvent) => {
      if (event.target instanceof Node && !picker.current?.contains(event.target)) setOpen(false);
    };
    document.addEventListener('pointerdown', outside);
    return () => document.removeEventListener('pointerdown', outside);
  }, [open]);

  function openMenu(index: number) {
    initialIndex.current = index;
    setOpen(true);
  }

  function closeMenu() {
    setOpen(false);
    trigger.current?.focus();
  }

  function select(value: Theme) {
    setTheme(value);
    try { localStorage.setItem(storageKey, value); } catch {}
    closeMenu();
  }

  function navigate(event: TargetedKeyboardEvent<HTMLDivElement>) {
    const items = [...event.currentTarget.querySelectorAll('button')];
    const index = items.findIndex(item => item === document.activeElement);
    let next: number;
    switch (event.key) {
      case 'ArrowDown': next = (index + 1) % items.length; break;
      case 'ArrowUp': next = (index + items.length - 1) % items.length; break;
      case 'Home': next = 0; break;
      case 'End': next = items.length - 1; break;
      case 'Escape': event.preventDefault(); closeMenu(); return;
      case 'Tab': setOpen(false); return;
      default: return;
    }
    event.preventDefault();
    items[next]?.focus();
  }

  return (
    <div class="theme" ref={picker} onFocusOut={event => {
      if (event.relatedTarget instanceof Node && !event.currentTarget.contains(event.relatedTarget)) setOpen(false);
    }}>
      <span aria-hidden="true">主题</span>
      <button ref={trigger} class="theme-trigger" type="button" id="theme" aria-label={`主题：${labels[theme]}`}
        aria-haspopup="menu" aria-expanded={open} aria-controls={open ? 'theme-menu' : undefined}
        onClick={() => open ? closeMenu() : openMenu(themes.indexOf(theme))} onKeyDown={event => {
          if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
            event.preventDefault();
            openMenu(event.key === 'ArrowDown' ? 0 : themes.length - 1);
          }
      }}>
        {labels[theme]} <Icon name="chevron" />
      </button>
      {open && (
        <div ref={menu} class="theme-menu" id="theme-menu" role="menu" aria-labelledby="theme" onKeyDown={navigate}>
          {themes.map(value => (
            <button key={value} type="button" role="menuitemradio" aria-checked={theme === value} tabIndex={-1}
              onClick={() => select(value)}>
              <Icon name="check" />{labels[value]}
            </button>
          ))}
        </div>
      )}
    </div>
  );
}
