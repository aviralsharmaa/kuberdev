pub const Page = enum {
    overview,
    resources,
    kubernetes,
    aws_cloud,
    terminal,
    connections,
    settings,

    pub fn title(page: Page) []const u8 {
        return switch (page) {
            .overview => "Overview",
            .resources => "Resource Usage",
            .kubernetes => "Kubernetes",
            .aws_cloud => "AWS Cloud",
            .terminal => "Terminal",
            .connections => "Clusters",
            .settings => "Settings",
        };
    }

    pub fn icon(page: Page) []const u8 {
        return switch (page) {
            .overview => "square.grid.2x2",
            .resources => "gauge.with.dots.needle.67percent",
            .kubernetes => "point.3.connected.trianglepath.dotted",
            .aws_cloud => "cloud",
            .terminal => "terminal",
            .connections => "server.rack",
            .settings => "gearshape",
        };
    }
};
