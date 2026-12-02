USE EDI3_TP8;
GO

IF OBJECT_ID(N'dbo.Cliente', N'U') IS NULL
   OR OBJECT_ID(N'dbo.Producto', N'U') IS NULL
   OR OBJECT_ID(N'dbo.OrdenCompra', N'U') IS NULL
   OR OBJECT_ID(N'dbo.DetalleOrdenCompra', N'U') IS NULL
   OR OBJECT_ID(N'dbo.Factura', N'U') IS NULL
   OR OBJECT_ID(N'dbo.Pago', N'U') IS NULL
   OR OBJECT_ID(N'dbo.Remito', N'U') IS NULL
   OR OBJECT_ID(N'dbo.DetalleRemito', N'U') IS NULL
    THROW 51020, 'Ejecute primero los scripts de creacion de la base EDI3_TP8.', 1;
GO

IF TYPE_ID(N'dbo.DetalleOrdenCompraTipo') IS NULL
    EXEC(N'CREATE TYPE dbo.DetalleOrdenCompraTipo AS TABLE
    (
        ProductoID INT NOT NULL,
        Cantidad DECIMAL(12,3) NOT NULL
    );');
GO

IF EXISTS (
    SELECT 1
    FROM sys.check_constraints
    WHERE parent_object_id = OBJECT_ID(N'dbo.Factura')
      AND definition LIKE N'%EstadoPago%'
      AND definition NOT LIKE N'%Pagada%'
)
BEGIN
    DECLARE @RestriccionesPago NVARCHAR(MAX) = N'';
    SELECT @RestriccionesPago +=
        N'ALTER TABLE dbo.Factura DROP CONSTRAINT ' + QUOTENAME(name) + N';'
    FROM sys.check_constraints
    WHERE parent_object_id = OBJECT_ID(N'dbo.Factura')
      AND definition LIKE N'%EstadoPago%'
      AND definition NOT LIKE N'%Pagada%';
    EXEC sys.sp_executesql @RestriccionesPago;
END;

IF NOT EXISTS (
    SELECT 1
    FROM sys.check_constraints
    WHERE parent_object_id = OBJECT_ID(N'dbo.Factura')
      AND name = N'CK_Factura_EstadoPago'
)
    ALTER TABLE dbo.Factura WITH CHECK
    ADD CONSTRAINT CK_Factura_EstadoPago
    CHECK (EstadoPago IN (N'Pendiente', N'Parcial', N'Pagada', N'Cancelada'));
GO

-- Registra una orden de compra y sus productos en una sola transaccion.
-- Valida cliente, productos y cantidades, y guarda el precio vigente de cada producto.
CREATE OR ALTER PROCEDURE dbo.usp_RegistrarOrdenCompra
    @ClienteID INT,
    @NumeroOC NVARCHAR(30),
    @Detalles dbo.DetalleOrdenCompraTipo READONLY,
    @FechaEntregaSolicitada DATE = NULL,
    @FechaOC DATETIME2 = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF NULLIF(LTRIM(RTRIM(@NumeroOC)), N'') IS NULL
        THROW 51021, 'El numero de orden de compra es obligatorio.', 1;

    IF NOT EXISTS (SELECT 1 FROM @Detalles)
        THROW 51022, 'La orden de compra debe incluir al menos un producto.', 1;

    IF EXISTS (SELECT 1 FROM @Detalles WHERE Cantidad <= 0)
        THROW 51023, 'La cantidad de cada producto debe ser mayor que cero.', 1;

    IF NOT EXISTS (
        SELECT 1 FROM dbo.Cliente
        WHERE ClienteID = @ClienteID AND Activo = 1
    )
        THROW 51024, 'El cliente no existe o esta inactivo.', 1;

    IF EXISTS (
        SELECT 1
        FROM @Detalles AS d
        LEFT JOIN dbo.Producto AS p ON p.ProductoID = d.ProductoID
        WHERE p.ProductoID IS NULL OR p.Activo = 0
    )
        THROW 51025, 'Todos los productos de la orden deben existir y estar activos.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @OrdenCompraID INT;
        INSERT INTO dbo.OrdenCompra
            (ClienteID, NumeroOC, FechaOC, FechaEntregaSolicitada, Estado)
        VALUES
            (@ClienteID, @NumeroOC, COALESCE(@FechaOC, SYSDATETIME()),
             @FechaEntregaSolicitada, N'Registrada');

        SET @OrdenCompraID = CONVERT(INT, SCOPE_IDENTITY());

        INSERT INTO dbo.DetalleOrdenCompra
            (OrdenCompraID, ProductoID, Cantidad, PrecioUnitario)
        SELECT @OrdenCompraID, d.ProductoID, d.Cantidad, p.PrecioUnitario
        FROM @Detalles AS d
        INNER JOIN dbo.Producto AS p ON p.ProductoID = d.ProductoID;

        COMMIT TRANSACTION;
        SELECT @OrdenCompraID AS OrdenCompraID;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- Genera la factura de una orden que aun no tenga una.
-- Calcula el importe total sumando las cantidades por sus precios unitarios.
CREATE OR ALTER PROCEDURE dbo.usp_GenerarFactura
    @OrdenCompraID INT,
    @NumeroFactura NVARCHAR(30)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF NULLIF(LTRIM(RTRIM(@NumeroFactura)), N'') IS NULL
        THROW 51026, 'El numero de factura es obligatorio.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        IF NOT EXISTS (
            SELECT 1
            FROM dbo.OrdenCompra WITH (UPDLOCK, HOLDLOCK)
            WHERE OrdenCompraID = @OrdenCompraID
        )
            THROW 51027, 'La orden de compra no existe.', 1;

        IF EXISTS (
            SELECT 1 FROM dbo.Factura
            WHERE OrdenCompraID = @OrdenCompraID
        )
            THROW 51028, 'La orden de compra ya tiene una factura.', 1;

        DECLARE @TotalCalculado DECIMAL(38,5);
        SELECT @TotalCalculado = SUM(d.Cantidad * d.PrecioUnitario)
        FROM dbo.DetalleOrdenCompra AS d
        WHERE d.OrdenCompraID = @OrdenCompraID;

        IF @TotalCalculado IS NULL
           OR ROUND(@TotalCalculado, 2) <= 0
           OR ROUND(@TotalCalculado, 2) > 9999999999.99
            THROW 51029, 'La orden no tiene detalle facturable o el total excede el limite permitido.', 1;

        DECLARE @FacturaID INT;
        INSERT INTO dbo.Factura (OrdenCompraID, NumeroFactura, ImporteTotal)
        VALUES (@OrdenCompraID, @NumeroFactura,
                CONVERT(DECIMAL(12,2), ROUND(@TotalCalculado, 2)));

        SET @FacturaID = CONVERT(INT, SCOPE_IDENTITY());

        COMMIT TRANSACTION;
        SELECT @FacturaID AS FacturaID;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- Registra un pago asociado a una factura.
-- Valida que la factura no este cancelada y que el pago no supere el saldo pendiente.
CREATE OR ALTER PROCEDURE dbo.usp_RegistrarPago
    @FacturaID INT,
    @Importe DECIMAL(12,2),
    @MedioPago NVARCHAR(30),
    @Referencia NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @Importe <= 0
        THROW 51030, 'El importe del pago debe ser mayor que cero.', 1;

    IF NULLIF(LTRIM(RTRIM(@MedioPago)), N'') IS NULL
        THROW 51031, 'El medio de pago es obligatorio.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @TotalFactura DECIMAL(12,2);
        DECLARE @EstadoPago NVARCHAR(20);

        SELECT @TotalFactura = ImporteTotal, @EstadoPago = EstadoPago
        FROM dbo.Factura WITH (UPDLOCK, HOLDLOCK)
        WHERE FacturaID = @FacturaID;

        IF @TotalFactura IS NULL
            THROW 51032, 'La factura no existe.', 1;

        IF @EstadoPago = N'Cancelada'
            THROW 51033, 'No se pueden registrar pagos para una factura cancelada.', 1;

        DECLARE @TotalPagado DECIMAL(38,2);
        SELECT @TotalPagado = COALESCE(SUM(Importe), 0)
        FROM dbo.Pago
        WHERE FacturaID = @FacturaID;

        IF @TotalPagado + @Importe > @TotalFactura
            THROW 51034, 'El pago supera el saldo pendiente de la factura.', 1;

        DECLARE @PagoID INT;
        INSERT INTO dbo.Pago (FacturaID, Importe, MedioPago, Referencia)
        VALUES (@FacturaID, @Importe, LTRIM(RTRIM(@MedioPago)), @Referencia);

        SET @PagoID = CONVERT(INT, SCOPE_IDENTITY());

        COMMIT TRANSACTION;
        SELECT @PagoID AS PagoID;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- Actualiza el estado de pago de las facturas cuando se insertan, modifican o eliminan pagos.
-- Impide que el total acumulado de pagos supere el importe de la factura.
CREATE OR ALTER TRIGGER dbo.TR_Pago_ActualizarEstadoFactura
ON dbo.Pago
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @FacturasAfectadas TABLE (FacturaID INT PRIMARY KEY);
    INSERT INTO @FacturasAfectadas (FacturaID)
    SELECT FacturaID FROM inserted
    UNION
    SELECT FacturaID FROM deleted;

    UPDATE f
    SET EstadoPago = f.EstadoPago
    FROM dbo.Factura AS f WITH (UPDLOCK, HOLDLOCK)
    INNER JOIN @FacturasAfectadas AS a ON a.FacturaID = f.FacturaID;

    IF EXISTS (
        SELECT 1
        FROM @FacturasAfectadas AS a
        INNER JOIN dbo.Factura AS f ON f.FacturaID = a.FacturaID
        INNER JOIN dbo.Pago AS p ON p.FacturaID = f.FacturaID
        GROUP BY f.FacturaID, f.ImporteTotal
        HAVING SUM(p.Importe) > f.ImporteTotal
    )
        THROW 51035, 'Los pagos acumulados no pueden superar el importe de la factura.', 1;

    UPDATE f
    SET EstadoPago =
        CASE
            WHEN f.EstadoPago = N'Cancelada' THEN N'Cancelada'
            WHEN COALESCE(p.TotalPagado, 0) = 0 THEN N'Pendiente'
            WHEN p.TotalPagado < f.ImporteTotal THEN N'Parcial'
            ELSE N'Pagada'
        END
    FROM dbo.Factura AS f
    INNER JOIN @FacturasAfectadas AS a ON a.FacturaID = f.FacturaID
    OUTER APPLY (
        SELECT SUM(pg.Importe) AS TotalPagado
        FROM dbo.Pago AS pg
        WHERE pg.FacturaID = f.FacturaID
    ) AS p;
END;
GO

-- Ajusta el stock al agregar, modificar o quitar detalles de un remito entregado.
-- Revierte la operacion si el stock disponible no alcanza para el ajuste.
CREATE OR ALTER TRIGGER dbo.TR_DetalleRemito_ActualizarStock
ON dbo.DetalleRemito
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Ajustes TABLE
    (
        ProductoID INT PRIMARY KEY,
        Cantidad DECIMAL(38,3) NOT NULL
    );

    INSERT INTO @Ajustes (ProductoID, Cantidad)
    SELECT movimientos.ProductoID, SUM(movimientos.Cantidad)
    FROM (
        SELECT i.ProductoID, CONVERT(DECIMAL(38,3), i.Cantidad) AS Cantidad
        FROM inserted AS i
        INNER JOIN dbo.Remito AS r ON r.RemitoID = i.RemitoID
        WHERE r.Estado = N'Entregado'

        UNION ALL

        SELECT d.ProductoID, -CONVERT(DECIMAL(38,3), d.Cantidad)
        FROM deleted AS d
        INNER JOIN dbo.Remito AS r ON r.RemitoID = d.RemitoID
        WHERE r.Estado = N'Entregado'
    ) AS movimientos
    GROUP BY movimientos.ProductoID
    HAVING SUM(movimientos.Cantidad) <> 0;

    UPDATE p
    SET StockActual = p.StockActual - a.Cantidad
    FROM dbo.Producto AS p
    INNER JOIN @Ajustes AS a ON a.ProductoID = p.ProductoID
    WHERE p.StockActual >= a.Cantidad;

    IF @@ROWCOUNT <> (SELECT COUNT(*) FROM @Ajustes)
        THROW 51036, 'Stock insuficiente para entregar el remito.', 1;
END;
GO

-- Descuenta stock al marcar un remito como entregado y lo restituye si deja de estarlo.
-- Aplica el cambio por cada producto incluido en los detalles del remito.
CREATE OR ALTER TRIGGER dbo.TR_Remito_ActualizarStock
ON dbo.Remito
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Cambios TABLE
    (
        RemitoID INT NOT NULL,
        Factor INT NOT NULL
    );

    INSERT INTO @Cambios (RemitoID, Factor)
    SELECT i.RemitoID,
           CASE WHEN i.Estado = N'Entregado' THEN 1 ELSE 0 END
           - CASE WHEN d.Estado = N'Entregado' THEN 1 ELSE 0 END
    FROM inserted AS i
    LEFT JOIN deleted AS d ON d.RemitoID = i.RemitoID
    WHERE CASE WHEN i.Estado = N'Entregado' THEN 1 ELSE 0 END
        <> CASE WHEN d.Estado = N'Entregado' THEN 1 ELSE 0 END

    UNION ALL

    SELECT d.RemitoID, -1
    FROM deleted AS d
    WHERE d.Estado = N'Entregado'
      AND NOT EXISTS (
          SELECT 1 FROM inserted AS i WHERE i.RemitoID = d.RemitoID
      );

    DECLARE @Ajustes TABLE
    (
        ProductoID INT PRIMARY KEY,
        Cantidad DECIMAL(38,3) NOT NULL
    );

    INSERT INTO @Ajustes (ProductoID, Cantidad)
    SELECT d.ProductoID, SUM(CONVERT(DECIMAL(38,3), d.Cantidad) * c.Factor)
    FROM @Cambios AS c
    INNER JOIN dbo.DetalleRemito AS d ON d.RemitoID = c.RemitoID
    GROUP BY d.ProductoID
    HAVING SUM(CONVERT(DECIMAL(38,3), d.Cantidad) * c.Factor) <> 0;

    UPDATE p
    SET StockActual = p.StockActual - a.Cantidad
    FROM dbo.Producto AS p
    INNER JOIN @Ajustes AS a ON a.ProductoID = p.ProductoID
    WHERE p.StockActual >= a.Cantidad;

    IF @@ROWCOUNT <> (SELECT COUNT(*) FROM @Ajustes)
        THROW 51037, 'Stock insuficiente para marcar el remito como entregado.', 1;
END;
GO
