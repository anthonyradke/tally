import { Switch } from 'react-native'

/** Web preview stand-in for the system switch. */
export function Toggle({ value, onChange, label }: { value: boolean; onChange: (on: boolean) => void; label: string }) {
  return <Switch value={value} onValueChange={onChange} accessibilityLabel={label} />
}
