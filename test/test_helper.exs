ExUnit.start()

# Exclude integration and USB tests by default
# Run with: mix test --include integration
# Run with: mix test --include usb
ExUnit.configure(exclude: [:integration, :usb])
