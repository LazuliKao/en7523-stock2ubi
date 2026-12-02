import type { ComponentChildren } from 'preact';

const paths = {
  device: 'M4.75 4.75h10.5a2 2 0 0 1 2 2v6.5a2 2 0 0 1-2 2H4.75a2 2 0 0 1-2-2v-6.5a2 2 0 0 1 2-2zM6 8l2 2-2 2m4.5 0h3',
  download: 'M10 3.5v9m-3.5-3.5 3.5 3.5 3.5-3.5M4 13v2a1 1 0 0 0 1 1h10a1 1 0 0 0 1-1v-2',
  flash: 'M11 2.75 4.75 11h4.5l-.25 6.25L15.25 9h-4.5z',
  recovery: 'M16.25 10a6.25 6.25 0 1 1-1.83-4.42l1.83 1.67m0-4v4h-4',
  warning: 'm8.7 4-5.5 9.5a1.5 1.5 0 0 0 1.3 2.25h11a1.5 1.5 0 0 0 1.3-2.25L11.3 4a1.5 1.5 0 0 0-2.6 0zM10 8v3m0 2.5h.01',
  chevron: 'm5 8 5 5 5-5',
  check: 'm4.5 10 3.5 3.5 7.5-7.5',
};

export function Icon({ name }: { name: keyof typeof paths }) {
  return <svg class="icon" viewBox="0 0 20 20" width="16" height="16" fill="none" stroke="currentColor" stroke-width="1.5" aria-hidden="true"><path d={paths[name]} /></svg>;
}

export function Step({ id, number, title, children }: {
  id: string;
  number: string;
  title: string;
  children: ComponentChildren;
}) {
  return (
    <section class="card" id={id} aria-labelledby={`${id}-title`}>
      <div class="card-title">
        <span class="step" aria-hidden="true">{number}</span>
        <h2 id={`${id}-title`}>{title}</h2>
      </div>
      {children}
    </section>
  );
}
