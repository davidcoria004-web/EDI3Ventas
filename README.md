# TP8 - Ventas Minoristas

Requisitos: .NET SDK 10, SQL Server LocalDB y sqlcmd.

Desde la carpeta TP8, instalar la base nueva:

```powershell
sqlcmd -S "(localdb)\MSSQLLocalDB" -E -b -i .\SQL\01_Base_SQLedi3.sql
sqlcmd -S "(localdb)\MSSQLLocalDB" -E -b -i .\SQL\02_Detalle_OrdenCompra.sql
sqlcmd -S "(localdb)\MSSQLLocalDB" -E -b -i .\SQL\04_Categoria_y_FechaSolicitada.sql
sqlcmd -S "(localdb)\MSSQLLocalDB" -E -b -i .\SQL\05_Pedido_a_OrdenCompra.sql
sqlcmd -S "(localdb)\MSSQLLocalDB" -E -b -i .\SQL\06_Procedimientos_y_Triggers.sql
```

Las órdenes de compra se registran directamente con cliente, productos y cantidades. Para una base
existente, ejecutar también la migración `05_Pedido_a_OrdenCompra.sql` para trasladar los datos
anteriores y retirar las tablas del flujo anterior.

El script `06_Procedimientos_y_Triggers.sql` incorpora:

- `dbo.usp_RegistrarOrdenCompra`: registra una orden y sus detalles en una transacción; toma el precio vigente de cada producto.
- `dbo.usp_GenerarFactura`: emite una factura calculando el total desde el detalle de la orden.
- `dbo.usp_RegistrarPago`: registra pagos sin permitir superar el saldo pendiente.
- `dbo.TR_Pago_ActualizarEstadoFactura`: mantiene el estado de pago (`Pendiente`, `Parcial` o `Pagada`) y evita sobrepagos incluso ante inserciones directas.
- `dbo.TR_Remito_ActualizarStock` y `dbo.TR_DetalleRemito_ActualizarStock`: descuentan stock al marcar un remito como `Entregado` y revierten o ajustan el inventario si cambia su estado o detalle. Si no alcanza el stock, la operación se revierte.

Ejemplo de registro de orden (reemplace el cliente y producto por IDs existentes):

```sql
DECLARE @Detalles dbo.DetalleOrdenCompraTipo;
INSERT INTO @Detalles (ProductoID, Cantidad) VALUES (1, 2.000);

EXEC dbo.usp_RegistrarOrdenCompra
    @ClienteID = 1,
    @NumeroOC = N'OC-0001',
    @Detalles = @Detalles;
```

Compilar:

```powershell
dotnet build .\TP8.slnx -c Release
```

API:

```powershell
dotnet run -c Release --project .\Api\EDI3Ventas.csproj --launch-profile http
```

Cliente (segunda terminal):

```powershell
dotnet run -c Release --project .\Cliente\EDI3Ventas.Cliente.csproj
```