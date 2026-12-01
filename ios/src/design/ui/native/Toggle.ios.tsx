import { Host, Toggle as SwiftToggle } from '@expo/ui/swift-ui'
import { labelsHidden } from '@expo/ui/swift-ui/modifiers'

/** The system switch, drawn by SwiftUI at its own size. React Native's Switch reports the old switch's size, and
 *  iOS 26's larger one then sat off center in its row. */
export function Toggle({ value, onChange, label }: { value: boolean; onChange: (on: boolean) => void; label: string }) {
  return (
    <Host matchContents>
      <SwiftToggle isOn={value} label={label} onIsOnChange={onChange} modifiers={[labelsHidden()]} />
    </Host>
  )
}
