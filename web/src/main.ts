import { mount } from 'svelte'
// Brand fonts, self-hosted so SCOUT works offline and never waits on a CDN.
// IBM Plex Sans Thai covers both Thai and Latin; General Sans (the CI's Latin face) is
// used only if installed locally because it is not packaged for npm.
import '@fontsource/ibm-plex-sans-thai/thai-400.css'
import '@fontsource/ibm-plex-sans-thai/thai-500.css'
import '@fontsource/ibm-plex-sans-thai/thai-600.css'
import '@fontsource/ibm-plex-sans-thai/latin-400.css'
import '@fontsource/ibm-plex-sans-thai/latin-500.css'
import '@fontsource/ibm-plex-sans-thai/latin-600.css'
import '@fontsource/jetbrains-mono/latin-400.css'
import '@fontsource/jetbrains-mono/latin-500.css'
import './app.css'
import App from './App.svelte'

mount(App, { target: document.getElementById('app')! })
