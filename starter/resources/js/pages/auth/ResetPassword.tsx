import { useForm } from '@inertiajs/react';
import type { FormEvent } from 'react';

import { Field, Submit } from '../../components/Form';
import AuthLayout from '../../layouts/AuthLayout';

interface Props {
    token: string;
    email: string;
}

export default function ResetPassword({ token, email }: Props) {
    const form = useForm({ token, email, password: '', password_confirmation: '' });

    function submit(event: FormEvent) {
        event.preventDefault();
        form.post('/reset-password', { onFinish: () => form.reset('password', 'password_confirmation') });
    }

    return (
        <AuthLayout title="Reset password" description="Please enter your new password below">
            <form onSubmit={submit} className="grid gap-5">
                <Field
                    id="email"
                    type="email"
                    label="Email"
                    readOnly
                    autoComplete="email"
                    value={form.data.email}
                    error={form.errors.email}
                />
                <Field
                    id="password"
                    type="password"
                    label="Password"
                    required
                    autoFocus
                    autoComplete="new-password"
                    placeholder="Password"
                    value={form.data.password}
                    onChange={(e) => form.setData('password', e.target.value)}
                    error={form.errors.password}
                />
                <Field
                    id="password_confirmation"
                    type="password"
                    label="Confirm password"
                    required
                    autoComplete="new-password"
                    placeholder="Confirm password"
                    value={form.data.password_confirmation}
                    onChange={(e) => form.setData('password_confirmation', e.target.value)}
                    error={form.errors.password_confirmation}
                />
                <Submit disabled={form.processing}>Reset password</Submit>
            </form>
        </AuthLayout>
    );
}
