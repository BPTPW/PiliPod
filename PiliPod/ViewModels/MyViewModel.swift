//
//  MyViewModel.swift
//  PiliPod
//
//  Created by co on 2026/5/21.
//

import Combine
import Foundation

@MainActor
final class MyViewModel: ObservableObject {
    @Published var user: UserCard?
    @Published var stat: MyStat?

    func loadUser() async {
        #if DEBUG
            if PreviewSamples.isActive {
                user = UserCard(
                    mid: 1, name: PreviewSamples.author, face: PreviewSamples.avatar, money: 128.5,
                    levelInfo: .init(
                        currentLevel: 5,
                        currentMin: 10800,
                        currentExp: 15000,
                        nextExp: "28800"
                    ),
                    vipStatus: 1, vipNicknameColor: "#FB7299", vip: nil
                )
                stat = MyStat(following: 56, follower: 123_456, dynamicCount: 32)
                return
            }
        #endif
        guard LoginSession.shared.isLogin else {
            user = nil
            stat = nil
            return
        }

        do {
            async let userInfo = BiliAPI.shared.fetchMyInfo()
            async let userStat = BiliAPI.shared.fetchMyStat()

            user = try await userInfo
            stat = try await userStat
        } catch {
            ErrorLogService.record(error, context: "加载我的资料")
            print(error)
        }
    }
}
