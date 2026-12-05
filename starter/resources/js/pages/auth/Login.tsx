import { Link, useForm } from '@inertiajs/react';
import type { FormEvent } from 'react';

import { Field, Status, Submit, textLink } from '../../components/Form';
import AuthLayout from '../../layouts/AuthLayout';

interface Props {
    status?: string | null;
    canResetPassword: boolean;
    canRegister: boolean;
}

export default function Login({ status, canResetPassword, canRegister }: Props) {
    const form = useForm({ email: '', password: '', remember: false });

    function submit(event: FormEvent) {
        event.preventDefault();
        form.post('/login', { onFinish: () => form.reset('password') });
    }

    return (
        <AuthLayout title="Log in to your account" description="Enter your email and password below to log in">
            <Status message={status} />
            <form onSubmit={submit} className="grid gap-5">
                <Field
                    id="email"
                    type="email"
                    label="Email address"
                    required
                    autoFocus
                    autoComplete="email"
                    placeholder="email@example.com"
                    value={form.data.email}
                    onChange={(e) => form.setData('email', e.target.value)}
                    error={form.errors.email}
                />
                <Field
                    id="password"
                    type="password"
                    label="Password"
                    required
                    autoComplete="current-password"
                    placeholder="Password"
                    value={form.data.password}
                    onChange={(e) => form.setData('password', e.target.value)}
                    error={form.errors.password}
                    aside={
                        canResetPassword && (
                            <Link href="/forgot-password" className={`text-sm ${textLink}`}>
                                Forgot password?
                            </Link>
                        )
                    }
                />
                <label className="flex items-center gap-2 text-sm">
                    <input
                        type="checkbox"
                        checked={form.data.remember}
                        onChange={(e) => form.setData('remember', e.target.checked)}
                    />
                    Remember me
                </label>
                <Submit disabled={form.processing}>Log in</Submit>
            </form>
            {canRegister && (
                <p className="mt-6 text-center text-sm text-[#706f6c]">
                    Don't have an account?{' '}
                    <Link href="/register" className={textLink}>
                        Sign up
                    </Link>
                </p>
            )}
        </AuthLayout>
    );
}
