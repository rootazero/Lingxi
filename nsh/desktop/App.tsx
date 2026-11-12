import { mount, Text, View } from "nsh";
import { contractVersion } from "./native";

function App() {
  return (
    <View>
      <Text>灵犀 Windows L1</Text>
      <Text>contractVersion: {contractVersion()}</Text>
    </View>
  );
}

mount(App);
