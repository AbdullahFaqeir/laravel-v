import { Link, usePage } from '@inertiajs/react';
import { useEffect, useRef, useState } from 'react';

import laravel from '../../images/laravel.svg';
import sky from '../../images/sky.webp';

interface Props {
    laravelVersion: string;
}

const docs = 'https://laravel.com/docs';

interface Shared {
    auth: { user: { name: string } | null };
    [key: string]: unknown;
}

const navLink =
    'rounded-sm border border-transparent px-5 py-1.5 text-sm leading-normal text-[#1b1b18] hover:border-[#19140035]';

export default function Welcome({ laravelVersion }: Props) {
    const { auth } = usePage<Shared>().props;

    return (
        <>
            <div className="relative flex min-h-screen flex-col items-center justify-center overflow-hidden bg-white text-[#706f6c]">
                <Terrain />

                <nav className="absolute top-6 right-6 z-10 flex items-center gap-2">
                    {auth.user ? (
                        <Link href="/dashboard" className={navLink}>
                            Dashboard
                        </Link>
                    ) : (
                        <>
                            <Link href="/login" className={navLink}>
                                Log in
                            </Link>
                            <Link href="/register" className={`${navLink} border-[#19140035]`}>
                                Register
                            </Link>
                        </>
                    )}
                </nav>

                <footer className="absolute inset-x-0 bottom-6 flex items-center justify-center gap-4">
                    <img
                        src={laravel}
                        alt="Laravel"
                        title={`Laravel for V v${laravelVersion}`}
                        className="h-6 w-auto opacity-65"
                    />
                    <a
                        href={docs}
                        target="_blank"
                        className="font-medium text-zinc-400 underline decoration-zinc-500/30 underline-offset-4 transition hover:decoration-zinc-500 text-[11px]"
                    >
                        Documentation
                    </a>
                </footer>
            </div>
        </>
    );
}

/** Draws the WebGPU terrain, keeping the sky image for browsers without WebGPU. */
function Terrain() {
    const canvas = useRef<HTMLCanvasElement>(null);
    const [rendering, setRendering] = useState(false);

    useEffect(() => {
        let stop: (() => void) | undefined;
        let cancelled = false;

        import('../welcome/terrain')
            .then(({ renderTerrain }) => {
                if (cancelled || !canvas.current) return;
                return renderTerrain(canvas.current);
            })
            .then((dispose) => {
                if (!dispose) return;
                if (cancelled) return dispose();
                stop = dispose;
                setRendering(true);
            })
            .catch(() => undefined);

        return () => {
            cancelled = true;
            stop?.();
        };
    }, []);

    return (
        <>
            {!rendering && (
                <div
                    className="absolute inset-0 bg-cover bg-top bg-no-repeat opacity-20"
                    style={{ backgroundImage: `url(${sky})` }}
                />
            )}
            <canvas ref={canvas} aria-hidden className="pointer-events-none absolute inset-0 size-full" />
        </>
    );
}
