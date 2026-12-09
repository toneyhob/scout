<script module lang="ts">
  // 24-unit grid, 1.5 stroke, drawn with currentColor. `record` is the only filled shape.
  const paths = {
    network: ['M3 12h4l2.5-6 4 12 2.5-6h5'],
    flame: ['M12 3c1 3.5 5 5.5 5 10a5 5 0 0 1-10 0c0-1.8.8-3 2-4 .2 1.5 1 2.2 1.8 2.2C10.5 8.5 11 5.5 12 3z'],
    checklist: ['M4 6.5l1.5 1.5L8 5.5', 'M4 12.5l1.5 1.5L8 11.5', 'M4 18.5l1.5 1.5L8 17.5', 'M12 7h8', 'M12 13h8', 'M12 19h8'],
    globe: ['M12 2.5a9.5 9.5 0 1 0 0 19 9.5 9.5 0 0 0 0-19z', 'M2.5 12h19', 'M12 2.5c2.5 2.6 3.8 5.8 3.8 9.5s-1.3 6.9-3.8 9.5', 'M12 2.5C9.5 5.1 8.2 8.3 8.2 12s1.3 6.9 3.8 9.5'],
    sun: ['M12 8a4 4 0 1 0 0 8 4 4 0 0 0 0-8z', 'M12 2.5v2', 'M12 19.5v2', 'M2.5 12h2', 'M19.5 12h2', 'M5.3 5.3l1.4 1.4', 'M17.3 17.3l1.4 1.4', 'M5.3 18.7l1.4-1.4', 'M17.3 6.7l1.4-1.4'],
    moon: ['M20 14.5A8 8 0 0 1 9.5 4a8 8 0 1 0 10.5 10.5z'],
    'device-tv': ['M4 6.5h16a1 1 0 0 1 1 1v9a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1v-9a1 1 0 0 1 1-1z', 'M9 21h6', 'M12 17.5V21'],
    'sidebar-expand': ['M4 5h16a1 1 0 0 1 1 1v12a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V6a1 1 0 0 1 1-1z', 'M9 5v14', 'M13.5 10l2 2-2 2'],
    'sidebar-collapse': ['M4 5h16a1 1 0 0 1 1 1v12a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V6a1 1 0 0 1 1-1z', 'M9 5v14', 'M16 10l-2 2 2 2'],
    search: ['M10.5 4a6.5 6.5 0 1 0 0 13 6.5 6.5 0 0 0 0-13z', 'M15.5 15.5L20 20'],
    pause: ['M8.5 5v14', 'M15.5 5v14'],
    play: ['M7 4.5v15l12-7.5z'],
    trash: ['M4 7h16', 'M9.5 7V4.5h5V7', 'M6 7l1 13h10l1-13', 'M10 11v6', 'M14 11v6'],
    download: ['M12 4v11', 'M7.5 10.5L12 15l4.5-4.5', 'M4.5 19.5h15'],
    settings: ['M4 7h9', 'M17 7h3', 'M15 5v4', 'M4 17h3', 'M11 17h9', 'M9 15v4', 'M4 12h16'],
    plus: ['M12 5v14', 'M5 12h14'],
    x: ['M6 6l12 12', 'M18 6L6 18'],
    'chevron-down': ['M6 9.5l6 6 6-6'],
    more: ['M5.5 12h.01', 'M12 12h.01', 'M18.5 12h.01'],
    info: ['M12 3.5a8.5 8.5 0 1 0 0 17 8.5 8.5 0 0 0 0-17z', 'M12 11v5.5', 'M12 7.75h.01'],
    record: ['M12 5.5a6.5 6.5 0 1 0 0 13 6.5 6.5 0 0 0 0-13z'],
    copy: ['M9 9h10a1 1 0 0 1 1 1v9a1 1 0 0 1-1 1H9a1 1 0 0 1-1-1v-9a1 1 0 0 1 1-1z', 'M16 9V5a1 1 0 0 0-1-1H5a1 1 0 0 0-1 1v9a1 1 0 0 0 1 1h3'],
    database: ['M12 4c4.4 0 7.5 1.3 7.5 3s-3.1 3-7.5 3-7.5-1.3-7.5-3 3.1-3 7.5-3z', 'M4.5 7v10c0 1.7 3.1 3 7.5 3s7.5-1.3 7.5-3V7', 'M4.5 12c0 1.7 3.1 3 7.5 3s7.5-1.3 7.5-3'],
    lock: ['M6 11h12a1 1 0 0 1 1 1v7a1 1 0 0 1-1 1H6a1 1 0 0 1-1-1v-7a1 1 0 0 1 1-1z', 'M8 11V8a4 4 0 0 1 8 0v3'],
  } as const

  export type IconName = keyof typeof paths
</script>

<script lang="ts">
  let { name, size = 16 }: { name: IconName; size?: 16 | 20 } = $props()
</script>

<svg width={size} height={size} viewBox="0 0 24 24" aria-hidden="true"
     fill={name === 'record' ? 'currentColor' : 'none'} stroke="currentColor" stroke-width="1.5"
     stroke-linecap="round" stroke-linejoin="round">
  {#each paths[name] as d}<path {d} />{/each}
</svg>
