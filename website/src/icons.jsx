const paths = {
  download: () => <path attr:d="M12 3v12m-4-4 4 4 4-4M5 16v4h14v-4" />,
  awake: () => <path attr:d="M12 3v9m-5-6a8 8 0 1 0 10 0" />,
  check: () => <path attr:d="m5 12 4 4L19 6" />,
  agent: () => <path attr:d="M2 12h5l3-6 4 12 3-6h5" />,
  remote: () => <><rect attr:x="3" attr:y="4" attr:width="18" attr:height="13" attr:rx="2" /><path attr:d="M8 21h8m-4-4v4" /></>,
  displayOff: () => <path attr:d="M9 4h10a2 2 0 0 1 2 2v8M3 5v10a2 2 0 0 0 2 2h12m-9 4h8m-4-4v4M3 3l18 18" />,
  github: () => <path attr:fill="currentColor" attr:stroke="none" attr:d="M12 .9a11.1 11.1 0 0 0-3.5 21.6c.6.1.8-.2.8-.5v-2.1c-3.1.7-3.8-1.3-3.8-1.3-.5-1.3-1.2-1.6-1.2-1.6-1-.7.1-.7.1-.7 1.1.1 1.7 1.2 1.7 1.2 1 1.7 2.7 1.2 3.3.9.1-.7.4-1.2.7-1.5-2.5-.3-5.1-1.3-5.1-5.5 0-1.2.4-2.2 1.2-3-.1-.3-.5-1.4.1-3 0 0 1-.3 3.1 1.2a10.8 10.8 0 0 1 5.6 0c2.1-1.5 3.1-1.2 3.1-1.2.6 1.6.2 2.7.1 3 .8.8 1.2 1.8 1.2 3 0 4.3-2.6 5.2-5.1 5.5.4.4.7 1 .7 2v3.1c0 .3.2.6.8.5A11.1 11.1 0 0 0 12 .9Z" />,
};

export function icon(name) {
  return <svg attr:width="20" attr:height="20" attr:viewBox="0 0 24 24" attr:fill="none" attr:stroke="currentColor" attr:stroke-width="1.6" attr:stroke-linecap="round" attr:stroke-linejoin="round" aria-hidden="true">{paths[name]()}</svg>;
}
