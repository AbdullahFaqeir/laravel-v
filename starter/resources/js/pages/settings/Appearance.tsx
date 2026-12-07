import SettingsLayout, { Section } from '../../layouts/SettingsLayout';
import { useAppearance, type Appearance } from '../../appearance';

const choices: { value: Appearance; label: string }[] = [
    { value: 'light', label: 'Light' },
    { value: 'dark', label: 'Dark' },
    { value: 'system', label: 'System' },
];

export default function AppearancePage() {
    const { appearance, updateAppearance } = useAppearance();

    return (
        <SettingsLayout title="Appearance settings">
            <Section title="Appearance settings" description="Update your account's appearance settings">
                <div className="inline-flex w-fit gap-1 rounded-lg bg-[#19140010] p-1 dark:bg-[#ffffff15]">
                    {choices.map((choice) => (
                        <button
                            key={choice.value}
                            type="button"
                            onClick={() => updateAppearance(choice.value)}
                            className={`rounded-md px-3.5 py-1.5 text-sm transition ${
                                appearance === choice.value
                                    ? 'bg-white shadow-xs dark:bg-[#3E3E3A]'
                                    : 'text-[#706f6c] hover:text-[#1b1b18] dark:text-[#A1A09A] dark:hover:text-[#EDEDEC]'
                            }`}
                        >
                            {choice.label}
                        </button>
                    ))}
                </div>
            </Section>
        </SettingsLayout>
    );
}
