import SwiftUI

struct SplashView: View {
    @State private var logoOpacity: Double = 0
    @State private var logoScale: CGFloat = 0.94
    @State private var glow: Double = 0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            RadialGradient(colors: [AppTheme.accent.opacity(0.16 * glow), .clear],
                           center: .center, startRadius: 10, endRadius: 260)
                .ignoresSafeArea()

            VStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(AppTheme.accent)
                        .frame(width: 84, height: 84)
                        .shadow(color: AppTheme.accent.opacity(0.45), radius: 24, y: 8)
                    Text("RR")
                        .font(.system(size: 34, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                }
                Text("RR影视")
                    .font(.system(size: 25, weight: .bold))
                    .foregroundStyle(.white)
                    .tracking(2)
                Text("私人影院")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.42))
                    .tracking(4)
            }
            .opacity(logoOpacity)
            .scaleEffect(logoScale)

            VStack {
                Spacer()
                Text("本地播放 · 数据仅存于本机")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.25))
                    .padding(.bottom, 42)
            }
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.7)) {
                logoOpacity = 1
                logoScale = 1
                glow = 1
            }
        }
    }
}
