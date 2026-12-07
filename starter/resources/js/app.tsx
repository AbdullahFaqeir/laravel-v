import '../css/app.css';
import { createInertiaApp } from '@inertiajs/react';

import { initializeTheme } from './appearance';

void createInertiaApp({
    serverHead: true,
    progress: {
        color: '#F53003',
    },
});

// The appearance the user picked in the settings.
initializeTheme();
